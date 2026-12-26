module Fhir
  # Resolves the search criteria of a conditional interaction (If-None-Exist,
  # conditional update, conditional reference) to zero, one, or many current
  # records of a resource type.
  #
  # Unlike plain search -- which is lenient and silently ignores unknown
  # parameters -- conditional criteria are strict: an empty or unrecognized
  # criteria set, an empty value (`identifier=`) or an unreadable one
  # (`date=2026-02-30`) is rejected as :invalid rather than silently matching
  # more resources than the client intended.
  class ConditionalMatch
    Result = Struct.new(:outcome, :record, :records, :diagnostics, keyword_init: true)

    # Returns a Result whose outcome is one of:
    #   :invalid  - criteria empty, or contains unsupported parameters/modifiers
    #               or empty/unreadable values
    #   :forbidden - a chain or _has reads a type outside the token's scopes
    #   :none     - no current (non-deleted) resource matches
    #   :one      - exactly one matches (record is set)
    #   :multiple - more than one matches
    #
    # context: see Fhir::Search. The searched type itself is not checked against
    # it: that is the caller's (the scope check of the write covers it).
    def self.call(resource_type, criteria, context: nil)
      scope = strict_scope(resource_type, criteria, context)
      return scope if scope.is_a?(Result) # :invalid / :forbidden

      # Two records are enough to detect :multiple.
      records = scope.limit(2).to_a
      case records.length
      when 0 then Result.new(outcome: :none)
      when 1 then Result.new(outcome: :one, record: records.first)
      else
        Result.new(
          outcome: :multiple,
          diagnostics: "Multiple #{resource_type} resources match the conditional criteria"
        )
      end
    end

    # Every current record matching the criteria, for interactions that accept
    # multiple matches (conditional delete with conditionalDelete: "multiple").
    # Outcomes: :invalid, :forbidden, :none, or :multiple with `records` set
    # (also for a single match -- the caller treats one and many alike).
    def self.all(resource_type, criteria, context: nil)
      scope = strict_scope(resource_type, criteria, context)
      return scope if scope.is_a?(Result) # :invalid / :forbidden

      records = scope.to_a
      return Result.new(outcome: :none, records: []) if records.empty?

      Result.new(outcome: :multiple, records: records)
    end

    # Runs the block in a transaction in which no other request can be between
    # "nothing matches these criteria" and "so I create it": two concurrent
    # requests with the same criteria run one after the other, and the second
    # finds what the first created.
    def self.serialize(resource_type, criteria)
      ActiveRecord::Base.transaction do
        lock!([[resource_type, criteria]])
        yield
      end
    end

    # Takes the locks behind .serialize for several [resource_type, criteria]
    # pairs, held until the surrounding transaction ends. Always in the same
    # order, so that two bundles naming the same criteria cannot deadlock.
    # `execute`, not a select: a cached result would skip the lock.
    def self.lock!(pairs)
      connection = ActiveRecord::Base.connection
      pairs.map { |resource_type, criteria| lock_key(resource_type, criteria) }.uniq.sort.each do |key|
        connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(#{connection.quote(key)}, 0))")
      end
    end

    # Independent of the order the criteria are written in.
    def self.lock_key(resource_type, criteria)
      clauses = SearchParams.parse(criteria.to_s).clauses
      "conditional|#{resource_type}?#{clauses.map { |c| [c.name, c.modifier, c.values.sort].to_json }.sort.join('&')}"
    end
    private_class_method :lock_key

    # The strictly-validated match scope (ordered for determinism), or an
    # :invalid / :forbidden Result. Unlike plain search -- lenient -- conditional criteria
    # reject unknown parameters, since a skipped clause would broaden the
    # criteria and select unintended resources. filtered_scope (not #call) so
    # result-shaping meta params in the criteria (_summary=count, _total=none,
    # _count/_offset paging) can never distort the decision.
    def self.strict_scope(resource_type, criteria, context)
      search_params = SearchParams.parse(criteria.to_s)
      if search_params.clauses.empty?
        return Result.new(
          outcome: :invalid,
          diagnostics: "Conditional criteria must contain at least one search parameter"
        )
      end

      empty = search_params.clauses.select { |clause| clause.values.any?(&:blank?) }.map(&:name)
      if empty.any?
        return Result.new(
          outcome: :invalid,
          diagnostics: "Empty value for search parameter(s) in conditional criteria: #{empty.uniq.join(', ')}"
        )
      end

      searcher = Search.new(resource_type, search_params, context: context)
      unsupported = searcher.unsupported_clause_names
      if unsupported.any?
        return Result.new(
          outcome: :invalid,
          diagnostics: "Unsupported search parameter(s) in conditional criteria: #{unsupported.join(', ')}"
        )
      end

      if (rejection = searcher.rejections.first)
        return Result.new(
          outcome: rejection.status == :forbidden ? :forbidden : :invalid, diagnostics: rejection.diagnostics
        )
      end

      searcher.filtered_scope.order(:id)
    end
    private_class_method :strict_scope
  end
end
