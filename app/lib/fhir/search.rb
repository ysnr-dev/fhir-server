module Fhir
  # Executes a FHIR search against a single resource type, driven by the declarative
  # parameter definitions registered per type (see Fhir::SearchDefinitions::*).
  #
  # Consumes a Fhir::SearchParams (normalized clauses) rather than a raw params Hash,
  # so repeated parameters (AND) and comma-joined values (OR) are both supported. Each
  # clause is combined into the scope as ONE SQL fragment with its values OR-joined
  # inside, and AND-ed across clauses -- this sidesteps ActiveRecord#or's requirement
  # that both sides of an OR be structurally identical relations.
  class Search
    DEFAULT_COUNT = 20
    # _count の上限。100 だと入院患者一覧・経過表・患者番号の採番のような「1 患者 /
    # 1 病棟ぶんを読み切る」検索が何ページも往復することになるため 500 にしている。
    # _include / _revinclude で添えるリソースはこの上限に数えない(IncludeResolver)。
    MAX_COUNT = 500

    DATE_PREFIX_PATTERN = /\A(eq|ne|ge|le|gt|lt|sa|eb|ap)(\d.*)\z/.freeze
    SUPPORTED_DATE_PREFIXES = %w[eq ne ge le gt lt sa eb ap].freeze

    # FHIR の date / dateTime の形(秒は省略可)。Time.zone.parse は "10" を今月 10 日、
    # "monday" を今日、"202608-02-04" を西暦 202608 年と読んでしまうので、形を先に確かめる。
    DATE_VALUE_PATTERN =
      /\A\d{4}(-\d{2}(-\d{2}(T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})?)?)?)?\z/.freeze

    BOOLEAN_VALUES = { "true" => true, "false" => false }.freeze

    # quantity は `[prefix]number[|system|code]`(prefix は eq ne ge le gt lt。省略は eq)。
    # 単位は一致だけを見る: `5.4|system|code` は system と code の両方、`5.4||code` は
    # code か unit のどちらか。単位換算(mg と g など)はしない。
    QUANTITY_PATTERN = /\A(eq|ne|ge|le|gt|lt)?(-?\d+(?:\.\d+)?)(?:\|([^|]*)(?:\|(.*))?)?\z/.freeze
    QUANTITY_SQL_OPERATORS = { "eq" => "=", "ne" => "<>", "ge" => ">=", "gt" => ">", "le" => "<=", "lt" => "<" }.freeze
    QUANTITY_JSONPATH_OPERATORS = QUANTITY_SQL_OPERATORS.merge("eq" => "==", "ne" => "!=").freeze

    STRING_MODIFIERS = %w[exact contains].freeze

    # How many chain targets are still matched by jsonb containment (one OR
    # term each) before the chain switches to a SQL join over the references.
    CHAIN_CONTAINMENT_LIMIT = 50

    # :not is supported on token and uri params only (the spec defines it for
    # token; reference/date negation is not implemented). Comma values negate as
    # a set: `status:not=a,b` matches resources whose value is neither a nor b
    # -- including resources that have no value at all, per the spec's
    # definition of :not.
    URI_MODIFIERS = %w[not].freeze
    # identifier:of-type=system|code|value matches Identifier.type + value;
    # identifier:text matches Identifier.type.text.
    IDENTIFIER_MODIFIERS = %w[of-type text].freeze

    # Where :text looks, relative to the token's element, per extraction kind
    # (Fhir::TokenExtractor). Primitive codes have no text or display, so :text
    # is unsupported on them.
    TOKEN_TEXT_SUFFIXES = {
      codeable_concept: %w[text coding.display],
      codeable_concept_list: %w[text coding.display],
      coding: %w[display],
      coding_list: %w[display],
      coding_list_nested: %w[display],
      identifier: %w[type.text]
    }.freeze
    IDENTIFIER_TEXT_PATHS = ['$."identifier"."type"."text"'].freeze

    # :missing accepts exactly one value, true or false; anything else makes the
    # clause unsupported (rejected in conditional criteria, skipped in search).
    MISSING_VALUES = [%w[true], %w[false]].freeze

    # _id, _lastUpdated and _tag behave like any other search param (comma-OR, repeat-AND).
    # _id is a token matched against the primary key column (backing: :column), never
    # via resource_tokens -- it has no coding and no token rows. _tag (meta.tag) is an
    # ordinary resource_tokens-backed token for every type; its rows come from
    # TokenExtractor::SYSTEM_TOKENS. It has no column, so it cannot be a _sort key.
    SYSTEM_PARAMS = {
      "_id" => { type: :token, column: :id, backing: :column },
      "_lastUpdated" => { type: :datetime, column: :last_updated },
      "_tag" => { type: :token }
    }.freeze

    Result = Struct.new(:records, :total, :count, :offset, keyword_init: true)

    # A clause that fails the request; status is the HTTP status symbol.
    Rejection = Struct.new(:status, :code, :diagnostics, keyword_init: true)

    attr_reader :resource_type

    def self.call(resource_type, search_params, context: nil, compartment_patient_id: nil)
      new(resource_type, search_params, context: context, compartment_patient_id: compartment_patient_id).call
    end

    # context: a Fhir::PatientContext confining results to one patient
    # compartment, a Fhir::ScopeContext limiting the types a chain or _has may
    # reach, or nil for an unrestricted search.
    # chain_depth: how many chain hops led to this (inner) searcher -- guards
    # multi-level chains against unbounded recursion.
    # include_deleted: also match deleted records (their last content and
    # search rows are kept). Only the criteria-filtered type history uses it, to
    # find resources whose versions to return; chain/_has inner queries still
    # see live records only.
    # compartment_patient_id: additionally narrow the matches to this patient's
    # compartment (compartment search). Applies to this searcher's own type
    # only -- it is not handed down to chain/_has inner queries.
    def initialize(resource_type, search_params, context: nil, chain_depth: 0, include_deleted: false,
                   compartment_patient_id: nil)
      entry = ResourceRegistry.entry_for(resource_type)
      @resource_type = resource_type
      @model = entry.fetch(:model)
      @search_param_defs = entry.fetch(:search_params)
      @token_specs = TokenExtractor::SYSTEM_TOKENS.merge(entry.fetch(:token_extraction))
      @extraction = entry.fetch(:extraction)
      @search_params = search_params
      @context = context
      @chain_depth = chain_depth
      @include_deleted = include_deleted
      @compartment_patient_id = compartment_patient_id
    end

    def call
      scope = filtered_scope
      total = compute_total(scope)
      count = clamped_count
      offset = clamped_offset
      records = count_only? ? [] : ordered(scope).limit(count).offset(offset)

      Result.new(records: records, total: total, count: count, offset: offset)
    end

    # The clause loop alone: every supported clause ANDed onto the base scope,
    # with no count/ordering/paging. Also the entry point for the INNER query of
    # a chained or _has clause, and for Fhir::ConditionalMatch.
    def filtered_scope
      # Callers turn rejections into an error response. Should one forget to, the
      # search matches nothing rather than more than was asked for.
      return model.none if rejections.any?

      # The compartment restriction replaces the base scope rather than being
      # ANDed on afterwards, so it also governs the INNER query of a chain or
      # _has -- otherwise `?_has:Observation:performer:code=X` would leak which
      # other patients have a matching Observation.
      scope = PatientContext.base_scope(resource_type, context)
      if compartment_patient_id
        scope = scope.merge(PatientCompartment.scope_for_patient_id(resource_type, compartment_patient_id))
      end
      scope = scope.unscope(where: :deleted) if include_deleted

      search_params.clauses.each do |clause|
        resolution = resolve_clause(clause)
        next unless resolution

        scope = apply_resolution(scope, resolution, clause)
      end

      scope
    end

    # Clauses that must fail the request whatever the handling preference:
    #   * an unsupported modifier on a parameter this server knows (the spec:
    #     servers SHALL reject it),
    #   * a value that cannot be read as the parameter's type (2026-02-30),
    #   * a chain or _has that reads a type the token's scopes do not cover.
    # Skipping any of them would answer with more than the client asked for.
    # Lenient handling is left with what the spec grants it: unknown parameters
    # and empty values. Chained clauses report the problems of their tail.
    def rejections
      @rejections ||= search_params.clauses.flat_map { |clause| clause_rejections(clause) }
    end

    # Names of clauses this searcher cannot honor (unknown parameter or
    # unsupported modifier). Plain search silently skips the unknown parameters
    # (lenient, per spec; for modifiers see #rejections); conditional
    # interactions (Fhir::ConditionalMatch) reject instead,
    # since a skipped clause would broaden the criteria and select unintended
    # resources.
    def unsupported_clause_names
      search_params.clauses.reject { |clause| resolve_clause(clause) }.map(&:name)
    end

    # _sort keys this searcher would silently drop (no sortable column). Plain
    # search ignores them; strict handling (Prefer: handling=strict) rejects.
    def unsupported_sort_names
      search_params.sort.to_s.split(",").filter_map do |token|
        name = token.strip.delete_prefix("-")
        next if name.blank?

        sort_column(name) ? nil : name
      end
    end

    # Public so _has resolution can look up the reference param (with aliases)
    # on the SOURCE type's searcher.
    def definition_for(name)
      return definitions[name] if definitions.key?(name)

      canonical = alias_index[name]
      canonical && definitions[canonical]
    end

    # The canonical PARAMS key a clause resolves to (resource_tokens.param_name is keyed
    # by canonical name, so an alias like `patient` must map back to `subject`).
    def canonical_name(name)
      alias_index[name] || name
    end

    private

    attr_reader :model, :search_param_defs, :search_params, :context, :chain_depth, :include_deleted,
                :compartment_patient_id, :token_specs, :extraction

    def definitions
      @definitions ||= SYSTEM_PARAMS.merge(search_param_defs)
    end

    def alias_index
      @alias_index ||= search_param_defs.each_with_object({}) do |(canonical, definition), idx|
        Array(definition[:aliases]).each { |a| idx[a] = canonical }
      end
    end

    def clause_rejections(clause)
      kind, definition, inner = resolve_clause(clause)
      case kind
      when nil then unsupported_modifier?(clause) ? [unsupported_modifier_rejection(clause)] : []
      when :plain
        clause.values.select { |value| malformed_value?(definition, value) }
                     .map { |value| malformed_value_rejection(definition, clause, value) }
      when :chain, :has
        readable_type?(inner.resource_type) ? inner.rejections : [unreadable_type_rejection(clause, inner.resource_type)]
      else []
      end
    end

    # Told apart from an unknown parameter by asking whether the name on its own
    # would have been honored. _has carries its whole path in the modifier
    # position and means nothing without it.
    def unsupported_modifier?(clause)
      return false if clause.modifier.nil?
      return true if clause.name == "_has"

      bare = SearchParams::Clause.new(name: clause.name, modifier: nil, values: clause.values)
      resolve_clause(bare).present?
    end

    # Empty values are not malformed: the spec has them ignored.
    def malformed_value?(definition, value)
      return false if value.blank?

      case definition[:type]
      when :date, :datetime then date_value_fragment(definition, value).nil?
      when :boolean then !BOOLEAN_VALUES.key?(token_code(value))
      else false
      end
    end

    def readable_type?(type)
      context.nil? || context.readable_type?(type)
    end

    def unsupported_modifier_rejection(clause)
      Rejection.new(
        status: :bad_request, code: "not-supported",
        diagnostics: "Unsupported modifier ':#{clause.modifier}' on search parameter '#{clause.name}'"
      )
    end

    def malformed_value_rejection(definition, clause, value)
      expected = definition[:type] == :boolean ? "true or false" : "a FHIR date (YYYY, YYYY-MM, YYYY-MM-DD or a dateTime)"
      Rejection.new(
        status: :bad_request, code: "value",
        diagnostics: "Invalid value '#{value}' for search parameter '#{clause.name}': must be #{expected}"
      )
    end

    def unreadable_type_rejection(clause, type)
      Rejection.new(
        status: :forbidden, code: "forbidden",
        diagnostics: "Insufficient scope: search parameter '#{clause.name}' reads #{type}, " \
                     "which the granted scopes do not cover"
      )
    end

    def supported_modifier?(definition, clause)
      modifier = clause.modifier
      return true if modifier.nil?

      case definition[:type]
      when :token then modifier == "not" || text_modifier?(clause) || below_modifier?(definition, clause)
      when :token_or_text
        STRING_MODIFIERS.include?(modifier) || text_modifier?(clause) || below_modifier?(definition, clause)
      when :string then STRING_MODIFIERS.include?(modifier)
      when :uri then URI_MODIFIERS.include?(modifier)
      when :boolean then modifier == "not"
      when :identifier then IDENTIFIER_MODIFIERS.include?(modifier)
      when :reference
        # :identifier, or a resource type (subject:Patient=23).
        modifier == "identifier" ? reference_element_path(definition).present? : ResourceRegistry.supported?(modifier)
      else false
      end
    end

    def text_modifier?(clause)
      clause.modifier == "text" && token_text_paths(clause.name).any?
    end

    # :below needs the resource_tokens rows, so _id (matched on its column) has none.
    def below_modifier?(definition, clause)
      clause.modifier == "below" && definition[:backing] != :column
    end

    # Single source of truth for whether (and how) a clause is honored, shared
    # by filtered_scope (skip on nil), rejections and unsupported_clause_names
    # (strict rejection on nil). Returns a tagged tuple:
    #   [:has, ref_definition, inner_search]
    #   [:chain, definition, inner_search]
    #   [:missing, definition]
    #   [:plain, definition]
    # or nil when the clause cannot be honored.
    def resolve_clause(clause)
      if (has = clause.has)
        return has_resolution(has, clause)
      end
      if (chain = clause.chain)
        return chain_resolution(chain, clause)
      end

      definition = definition_for(clause.name)
      return nil unless definition

      if clause.modifier == "missing"
        # A composite has no single element to be missing, and a per-component
        # value has no column to ask.
        return nil if definition[:type] == :composite || definition[:component]

        return MISSING_VALUES.include?(clause.values) ? [:missing, definition] : nil
      end

      supported_modifier?(definition, clause) ? [:plain, definition] : nil
    end

    def apply_resolution(scope, resolution, clause)
      kind, definition, inner = resolution
      case kind
      when :plain then apply_clause(scope, definition, clause)
      when :missing then missing_fragment(scope, definition, clause, clause.values == %w[true])
      when :chain then chain_fragment(scope, definition, inner)
      when :has then has_fragment(scope, definition, inner)
      end
    end

    # --- chained search / _has ------------------------------------------------

    # Chains may span up to this many dotted segments (location.partof.partof:
    # bed -> room -> ward). Each extra segment becomes one nested subquery, so
    # the cap bounds SQL depth; anything deeper is treated as unsupported.
    MAX_CHAIN_SEGMENTS = 3

    # _has tails stay single-level: a tail that is itself a chain or another
    # _has makes the whole clause unsupported.
    def chainable_tail?(param, tail_modifier)
      param != "_has" && !param.include?(".") && !tail_modifier.to_s.include?(".")
    end

    # subject:Patient.name=X / subject.name=X: valid iff the base is a reference
    # param whose (single) target type matches the explicit type when given, and
    # the target type fully supports the tail clause. The tail may itself be a
    # chain (location.partof.partof) -- the inner searcher resolves it
    # recursively, bounded by MAX_CHAIN_HOPS.
    def chain_resolution(chain, clause)
      definition = definition_for(chain.base)
      return nil unless definition && definition[:type] == :reference
      return nil if chain.target_type && chain.target_type != definition[:target_type]
      return nil if chain.param == "_has" || chain.tail_modifier.to_s.include?(".")
      # depth n の chain 解決は n+2 個目までのセグメントを消費する
      # (深さ 0: a.b、深さ 1: a.b.c)。上限を超える解決は許可しない。
      return nil if chain_depth >= MAX_CHAIN_SEGMENTS - 1
      return nil unless ResourceRegistry.entry_for(definition[:target_type])

      inner = inner_search(definition[:target_type], chain.param, chain.tail_modifier, clause.values)
      inner.unsupported_clause_names.empty? ? [:chain, definition, inner] : nil
    end

    # _has:Observation:patient:code=X: valid iff the source type is registered,
    # its ref param is a reference back to THIS type, and the source type fully
    # supports the tail clause.
    def has_resolution(has, clause)
      return nil unless ResourceRegistry.entry_for(has.source_type)
      return nil unless chainable_tail?(has.param, has.tail_modifier)

      inner = inner_search(has.source_type, has.param, has.tail_modifier, clause.values)
      ref_definition = inner.definition_for(has.ref_param)
      return nil unless ref_definition && ref_definition[:type] == :reference
      return nil unless ref_definition[:target_type] == resource_type
      return nil unless inner.unsupported_clause_names.empty?

      [:has, ref_definition, inner]
    end

    # The inner query holds exactly one clause -- the chain/_has tail. Comma
    # values OR inside it; repeated outer clauses AND as usual.
    def inner_search(type, param, tail_modifier, values)
      Search.new(type, SearchParams.new([
        SearchParams::Clause.new(name: param, modifier: tail_modifier, values: values)
      ]), context: context, chain_depth: chain_depth + 1)
    end

    def chain_fragment(scope, definition, inner)
      target_type = definition[:target_type]
      inner_scope = inner.filtered_scope

      unless definition[:multiple]
        # Pure SQL: column IN (SELECT 'Patient/' || id FROM ...). target_type
        # comes from the registry, never from client input.
        return scope.where(definition[:column] => inner_scope.select(Arel.sql("'#{target_type}/' || id")))
      end

      # 0..* references live in jsonb. A handful of targets is fastest as
      # containment (GIN-indexed), which needs concrete ref strings; past that
      # the OR list grows with the inner result (every prescription header of
      # the hospital), so the references are unnested and joined in SQL instead.
      # An empty inner result must yield zero matches, not a lenient skip.
      ids = inner_scope.limit(CHAIN_CONTAINMENT_LIMIT + 1).pluck(:id)
      return scope.none if ids.empty?

      if ids.size <= CHAIN_CONTAINMENT_LIMIT
        return where_or(scope, ids.map do |id|
          ["content @> ?", [JsonbReference.containment(definition, "#{target_type}/#{id}")]]
        end)
      end

      refs = JsonbReference.refs_sql(definition, "#{model.quoted_table_name}.content")
      targets = inner_scope.select(Arel.sql("'#{target_type}/' || id")).to_sql
      scope.where("EXISTS (SELECT 1 FROM (#{refs}) AS chain_refs WHERE chain_refs.ref IN (#{targets}))")
    end

    def has_fragment(scope, ref_definition, inner)
      inner_scope = inner.filtered_scope

      unless ref_definition[:multiple]
        # Concatenating on the OUTER side ('Patient/' || id) means a source row
        # referencing some other type simply never matches -- no prefix parsing.
        return scope.where(
          "'#{resource_type}/' || #{model.table_name}.id IN (#{inner_scope.select(ref_definition[:column]).to_sql})"
        )
      end

      # Multi-valued source references: unnest them in SQL (the twin of
      # IncludeResolver#collect_forward_refs) so the source rows never leave
      # the database.
      source = inner_scope.unscope(:select)
      refs = JsonbReference.refs_sql(ref_definition, "#{source.model.quoted_table_name}.content")
      referenced = source.joins("CROSS JOIN LATERAL (#{refs}) AS has_refs").select(Arel.sql("has_refs.ref")).to_sql
      scope.where("'#{resource_type}/' || #{model.table_name}.id IN (#{referenced})")
    end

    # --- :missing -------------------------------------------------------------

    def missing_fragment(scope, definition, clause, missing)
      case definition[:type]
      when :identifier
        ids = ResourceIdentifier.where(resource_type: resource_type).select(:resource_id)
        missing ? scope.where.not(id: ids) : scope.where(id: ids)
      when :token
        token_missing_fragment(scope, definition, clause, missing)
      when :token_or_text
        token_or_text_missing_fragment(scope, definition, clause, missing)
      when :date, :datetime
        if definition[:end_column]
          both_columns_missing(scope, definition[:column], definition[:end_column], missing)
        else
          null_fragment(scope, definition[:column], missing)
        end
      when :reference
        if definition[:element_match] || definition[:nested_path]
          # The array holds other kinds of element too (extension[] is shared,
          # and only some sections carry entry[]), so presence has to be asked of
          # the matching element, not the key.
          scope.where("#{missing ? 'NOT ' : ''}(content @> ?)", JsonbReference.presence_containment(definition))
        elsif definition[:multiple]
          # jsonb_exists() instead of the `?` operator, whose literal form would
          # collide with bind placeholders. A present-but-empty array counts as
          # not missing; the extractor never writes empty arrays.
          missing ? scope.where("NOT jsonb_exists(content, ?)", definition[:jsonb_key]) : scope.where("jsonb_exists(content, ?)", definition[:jsonb_key])
        else
          null_fragment(scope, definition[:column], missing)
        end
      else
        null_fragment(scope, definition[:column], missing)
      end
    end

    def null_fragment(scope, column, missing)
      scope.where("#{column} IS #{missing ? '' : 'NOT '}NULL")
    end

    def both_columns_missing(scope, first, second, missing)
      if missing
        scope.where("#{first} IS NULL AND #{second} IS NULL")
      else
        scope.where("#{first} IS NOT NULL OR #{second} IS NOT NULL")
      end
    end

    # present == has at least one resource_tokens row for this param (_id excepted:
    # it is column-backed, so its presence is the PK's nullability).
    def token_missing_fragment(scope, definition, clause, missing)
      return null_fragment(scope, definition[:column], missing) if definition[:backing] == :column

      ids = token_param_ids(clause)
      missing ? scope.where.not(id: ids) : scope.where(id: ids)
    end

    # token_or_text is missing only when BOTH the token rows and the text column are
    # absent; present when either exists. Built with Arel rather than interpolated
    # SQL so the table/column identifiers are never spliced into a raw string.
    def token_or_text_missing_fragment(scope, definition, clause, missing)
      table = model.arel_table
      text_col = table[definition[:text_column]]

      if missing
        scope.where.not(id: token_param_ids(clause)).where(text_col.eq(nil))
      else
        scope.where(table[:id].in(token_param_ids(clause).arel).or(text_col.not_eq(nil)))
      end
    end

    def token_param_ids(clause)
      ResourceToken.where(resource_type: resource_type, param_name: canonical_name(clause.name)).select(:resource_id)
    end

    def apply_clause(scope, definition, clause)
      case definition[:type]
      when :string
        string_fragment(scope, definition[:column], clause,
                        word_boundary: definition[:word_boundary], reduce: string_reducer(definition))
      when :token then token_fragment(scope, definition, clause)
      when :boolean then boolean_fragment(scope, definition[:column], clause)
      when :date, :datetime then date_fragment(scope, definition, clause)
      when :reference then reference_fragment(scope, definition, clause)
      when :identifier then identifier_fragment(scope, clause)
      when :token_or_text then token_or_text_fragment(scope, definition, clause)
      when :uri then uri_fragment(scope, definition, clause)
      when :quantity then quantity_fragment(scope, definition, clause)
      when :composite then composite_fragment(scope, definition, clause)
      else raise ArgumentError, "Unknown search param type: #{definition[:type]}"
      end
    end

    # --- :uri ----------------------------------------------------------------

    # FHIR `uri` search is exact string comparison by default (Questionnaire.url,
    # QuestionnaireResponse.questionnaire). Unlike :token the value is never
    # split on "|" -- a canonical carries its version that way
    # ("http://example.org/Questionnaire/q|1.0.0"), and that whole string is
    # what's stored. :not negates the same exact comparison. The :above / :below
    # modifiers are not implemented, so such a clause is rejected by
    # #supported_modifier? before reaching here.
    #
    # A canonical reference (canonical: true -- QuestionnaireResponse.questionnaire)
    # follows the spec's rule for canonicals instead: a value WITHOUT a version
    # matches every version of that url ("url" and "url|1.0.0" alike), a value
    # with one stays exact.
    def uri_fragment(scope, definition, clause)
      column = definition[:column]
      return scope if clause.values.empty?
      return canonical_fragment(scope, column, clause) if definition[:canonical]
      return scope.where(column => clause.values) unless clause.modifier == "not"

      # NOT IN alone would also drop NULL rows (NULL <> x is NULL); :not must
      # keep resources that have no value.
      attribute = model.arel_table[column]
      scope.where(attribute.eq(nil).or(attribute.not_in(clause.values)))
    end

    def canonical_fragment(scope, column, clause)
      qualified = "#{model.quoted_table_name}.#{model.connection.quote_column_name(column)}"
      fragments = clause.values.map do |value|
        next ["#{qualified} = ?", [value]] if value.include?("|")

        ["(#{qualified} = ? OR #{qualified} LIKE ?)", [value, "#{like_escape(value)}|%"]]
      end
      return where_or(scope, fragments) unless clause.modifier == "not"

      sql = fragments.map(&:first).join(" OR ")
      scope.where("#{qualified} IS NULL OR NOT (#{sql})", *fragments.flat_map(&:last))
    end

    # --- :string -----------------------------------------------------------

    # Columns that store a reduced form of the value -- digits alone (digits_only:
    # Patient#phone_digits), whitespace removed (compact:
    # QuestionnaireResponse#author_name_key) or kana-folded (fold_kana:
    # Patient#name_text) -- need the query value reduced the same way; a value that
    # reduces to nothing matches nothing.
    def string_fragment(scope, column, clause, word_boundary: false, reduce: nil)
      mode = string_mode(clause.modifier)
      where_or(scope, clause.values.map do |v|
        next string_value_fragment(column, v, mode, word_boundary) unless reduce

        reduced = FieldExtractor.public_send(reduce, v)
        reduced.empty? ? ["FALSE", []] : string_value_fragment(column, reduced, mode, word_boundary)
      end)
    end

    def string_reducer(definition)
      return :digits if definition[:digits_only]
      return :kana_fold if definition[:fold_kana]

      :compact_text if definition[:compact]
    end

    def string_mode(modifier)
      case modifier
      when "exact" then :exact
      when "contains" then :contains
      else :starts_with
      end
    end

    # word_boundary columns (space-joined multi-token extractions like Patient#given
    # or Patient#name_text) additionally match mid-string at a token boundary, since a
    # plain prefix match would miss anything but the first token.
    def string_value_fragment(column, value, mode, word_boundary)
      case mode
      when :exact
        return ["#{column} = ?", [value]] unless word_boundary

        ["(#{column} = ? OR #{column} LIKE ? OR #{column} LIKE ? OR #{column} LIKE ?)",
         [value, "#{like_escape(value)} %", "% #{like_escape(value)}", "% #{like_escape(value)} %"]]
      when :contains
        ["#{column} ILIKE ?", ["%#{like_escape(value)}%"]]
      else
        return ["#{column} ILIKE ?", ["#{like_escape(value)}%"]] unless word_boundary

        ["(#{column} ILIKE ? OR #{column} ILIKE ?)", ["#{like_escape(value)}%", "% #{like_escape(value)}%"]]
      end
    end

    def like_escape(str)
      str.gsub(/[%_\\]/) { |c| "\\#{c}" }
    end

    # --- :token / :token_or_text --------------------------------------------

    # Token search matches (system, code) rows in resource_tokens (one row per coding,
    # all codings), so `system|code` is honored and multi-coded elements are found by
    # any of their codings. _id is the sole exception (backing: :column): it matches the
    # primary-key column directly. The flat token columns (status, class_code, ...)
    # exist for _sort only and take no part in matching.
    def token_fragment(scope, definition, clause)
      return json_text_fragment(scope, token_text_paths(clause.name), clause) if clause.modifier == "text"

      negate = clause.modifier == "not"
      if definition[:backing] == :column
        return column_token_fragment(scope, definition[:column], clause, negate: negate)
      end

      token_ids = token_id_scope(canonical_name(clause.name), clause.values, below: clause.modifier == "below")
      return scope unless token_ids
      # :not excludes any resource with a matching token row; resources without
      # a row for this param (no value at all) match, per spec.
      negate ? scope.where.not(id: token_ids) : scope.where(id: token_ids)
    end

    def column_token_fragment(scope, column, clause, negate: false)
      codes = clause.values.map { |v| token_code(v) }
      return scope if codes.empty?
      return scope.where(column => codes) unless negate

      # NOT IN alone would also drop NULL rows (NULL <> x is NULL); :not must
      # keep resources that have no value.
      attribute = model.arel_table[column]
      scope.where(attribute.eq(nil).or(attribute.not_in(codes)))
    end

    def token_code(value)
      value.include?("|") ? value.split("|", 2).last : value
    end

    # A resource_tokens subquery selecting the resource_ids whose (system, code) rows
    # satisfy any of the clause values, or nil when there are no values to match.
    def token_id_scope(param_name, values, below: false)
      fragments = values.map { |v| token_value_fragment(v, below: below) }
      return nil if fragments.empty?

      sql = fragments.map(&:first).join(" OR ")
      binds = fragments.flat_map(&:last)
      ResourceToken.where(resource_type: resource_type, param_name: param_name).where(sql, *binds).select(:resource_id)
    end

    # The four FHIR token forms: `code` (any system), `system|code`, `system|` (any
    # code in the system), `|code` (code with no system).
    #
    # :below (below: true) turns the code comparison into a case-sensitive
    # prefix match; the system is still compared exactly. This is NOT the
    # spec's subsumption test (which needs the CodeSystem hierarchy) -- it is
    # right for code systems whose hierarchy is spelled out in the code itself
    # (ICD-10 "E11" -> "E11.9", YJ ingredient 7 digits, JLAC analyte 5 digits)
    # and meaningless for the others (LOINC, SNOMED CT). The prefix is served
    # by index_resource_tokens_on_code_prefix (text_pattern_ops).
    def token_value_fragment(value, below: false)
      return [code_condition(below), [code_operand(value, below)]] unless value.include?("|")

      system, code = value.split("|", 2)
      if system.empty?
        ["(system IS NULL AND #{code_condition(below)})", [code_operand(code, below)]]
      elsif code.empty?
        ["system = ?", [system]]
      else
        ["(system = ? AND #{code_condition(below)})", [system, code_operand(code, below)]]
      end
    end

    def code_condition(below)
      below ? "code LIKE ?" : "code = ?"
    end

    def code_operand(code, below)
      below ? "#{like_escape(code)}%" : code
    end

    # token side (resource_tokens membership) OR text side (text_column ILIKE). The
    # token subquery is embedded via to_sql so it can be OR-combined with the text
    # fragments, mirroring has_fragment.
    def token_or_text_fragment(scope, definition, clause)
      return json_text_fragment(scope, token_text_paths(clause.name), clause) if clause.modifier == "text"

      # :below is a statement about codes, so the free-text side sits it out.
      below = clause.modifier == "below"
      token_ids = token_id_scope(canonical_name(clause.name), clause.values, below: below)
      return token_ids ? scope.where(id: token_ids) : scope if below

      mode = string_mode(clause.modifier)
      fragments = []
      fragments << ["#{model.table_name}.id IN (#{token_ids.to_sql})", []] if token_ids
      clause.values.each do |v|
        fragments << string_value_fragment(definition[:text_column], v, mode, false)
      end
      where_or(scope, fragments)
    end

    # --- :text (token / identifier) --------------------------------------------

    # The jsonpaths :text reads for a token param: the CodeableConcept.text /
    # Coding.display / Identifier.type.text next to wherever its codes are
    # extracted from. Empty when the param is a primitive code (or _id).
    def token_text_paths(name)
      Array.wrap(token_specs[canonical_name(name)]).flat_map do |spec|
        TOKEN_TEXT_SUFFIXES.fetch(spec[:kind], []).map { |suffix| json_path("#{spec[:path]}.#{suffix}".split(".")) }
      end
    end

    # Keys are quoted so a path segment can never be read as jsonpath syntax.
    # Lax mode (the default) unwraps arrays at every step, which is how one path
    # covers both a single CodeableConcept and a list of them.
    def json_path(segments)
      "$#{segments.map { |segment| ".#{segment.to_json}" }.join}"
    end

    # :text is a string search (case-insensitive prefix) over the display text.
    # It reads `content` directly -- no index -- so it is meant to narrow an
    # already selective search, not to drive one.
    def json_text_fragment(scope, paths, clause)
      sql = "EXISTS (SELECT 1 FROM jsonb_path_query(#{model.table_name}.content, ?::jsonpath) AS t(v) " \
            "WHERE t.v #>> '{}' ILIKE ?)"
      where_or(scope, clause.values.product(paths).map { |value, path| [sql, [path, "#{like_escape(value)}%"]] })
    end

    # --- :identifier ---------------------------------------------------------

    def identifier_fragment(scope, clause)
      return json_text_fragment(scope, IDENTIFIER_TEXT_PATHS, clause) if clause.modifier == "text"
      return identifier_of_type_fragment(scope, clause) if clause.modifier == "of-type"

      fragments = clause.values.map { |v| identifier_value_fragment(v) }
      return scope if fragments.empty?

      sql = fragments.map(&:first).join(" OR ")
      binds = fragments.flat_map(&:last)
      ids = ResourceIdentifier.where(resource_type: resource_type).where(sql, *binds).select(:resource_id)
      scope.where(id: ids)
    end

    # The four FHIR identifier forms, mirroring token_value_fragment: `value`
    # (any system), `system|value`, `system|` (any value in the system), `|value`.
    def identifier_value_fragment(value)
      return ["value = ?", [value]] unless value.include?("|")

      system, val = value.split("|", 2)
      return ["(system IS NULL AND value = ?)", [val]] if system.empty?
      return ["system = ?", [system]] if val.empty?

      ["(system = ? AND value = ?)", [system, val]]
    end

    # identifier:of-type=system|code|value -- the identifier's type coding AND its
    # value, on the same Identifier (which is why this cannot go through
    # resource_identifiers, where the type is not kept). All three parts are
    # required by the spec; a malformed value matches nothing. Containment is
    # GIN-indexed; both shapes are asked because `identifier` is 0..* on most
    # types but a single Identifier on a few (Composition).
    def identifier_of_type_fragment(scope, clause)
      where_or(scope, clause.values.map do |raw|
        system, code, value = raw.split("|", 3)
        next ["FALSE", []] if [system, code, value].any?(&:blank?)

        identifier = { "type" => { "coding" => [{ "system" => system, "code" => code }] }, "value" => value }
        ["(#{model.table_name}.content @> ? OR #{model.table_name}.content @> ?)",
         [{ "identifier" => [identifier] }.to_json, { "identifier" => identifier }.to_json]]
      end)
    end

    # --- :boolean --------------------------------------------------------------

    # :not keeps the resources that have no value at all (active:not=false is
    # "true or unset"), like :not on a token.
    def boolean_fragment(scope, column, clause)
      values = clause.values.map { |v| BOOLEAN_VALUES[token_code(v)] }
      return scope.where(column => values) unless clause.modifier == "not"

      attribute = model.arel_table[column]
      scope.where(attribute.eq(nil).or(attribute.not_in(values)))
    end

    # --- :reference --------------------------------------------------------------

    def reference_fragment(scope, definition, clause)
      return reference_identifier_fragment(scope, definition, clause) if clause.modifier == "identifier"

      refs = reference_values(definition, clause)
      return scope.none if refs.empty?

      unless definition[:multiple]
        return scope.where(definition[:column] => refs)
      end

      # 0..* reference lives only in content; match array membership via jsonb
      # containment (GIN-indexed), mirroring Fhir::IncludeResolver#query_reverse.
      where_or(scope, refs.map { |ref| ["content @> ?", [JsonbReference.containment(definition, ref)]] })
    end

    # subject:Patient=23 is subject=Patient/23. A value that spells out another
    # type than the modifier (subject:Patient=Group/1) contradicts itself and
    # matches nothing.
    def reference_values(definition, clause)
      type = clause.modifier
      return clause.values.map { |v| qualify_reference(v, definition[:target_type]) } unless type

      clause.values.filter_map do |value|
        qualify_reference(value, type) if !value.include?("/") || value.match?(%r{(\A|/)#{Regexp.escape(type)}/})
      end
    end

    def qualify_reference(value, target_type)
      value.include?("/") ? value : "#{target_type}/#{value}"
    end

    # subject:identifier=system|value matches the logical reference carried in
    # the element itself (Reference.identifier) -- NOT the identifier of the
    # resource a literal reference points to; that is a chain
    # (subject.identifier=...).
    def reference_identifier_fragment(scope, definition, clause)
      path = reference_element_path(definition)
      where_or(scope, clause.values.map { |value| reference_identifier_value_fragment(definition, path, value) })
    end

    # The four token forms. Three are jsonb containment (GIN-indexed); `|value`
    # asks for the ABSENCE of a system, which containment cannot say, so it is a
    # jsonpath filter instead.
    def reference_identifier_value_fragment(definition, path, value)
      system, separator, rest = value.partition("|")
      identifier =
        if separator.empty? then { "value" => value }
        elsif system.empty? then nil
        elsif rest.empty? then { "system" => system }
        else { "system" => system, "value" => rest }
        end

      content = "#{model.table_name}.content"
      unless identifier
        # element_match (an extension's url) pins the array element before the
        # path goes on into it.
        head = json_path([path.first])
        head += " ? (#{element_match_filter(definition)})" if definition[:element_match]
        filter = "#{head}#{json_path(path.drop(1)).delete_prefix('$')} ? (@.\"value\" == $v && !exists(@.\"system\"))"
        return ["jsonb_path_exists(#{content}, ?::jsonpath, ?::jsonb)", [filter, { "v" => rest }.to_json]]
      end

      document =
        if definition[:multiple]
          JsonbReference.containment(definition.merge(ref_path: definition[:ref_path][0..-2] + ["identifier"]), identifier)
        else
          JsonbReference.nest(path, identifier).to_json
        end
      ["#{content} @> ?", [document]]
    end

    # Key path from the resource root to the Reference's `identifier` child, or
    # nil when the definition does not say where the Reference element is (a
    # column filled by a transform) -- :identifier is then unsupported.
    def reference_element_path(definition)
      if definition[:multiple]
        return nil unless definition[:ref_path]&.last == "reference"

        [definition[:jsonb_key], *Array(definition[:nested_path]), *definition[:ref_path][0..-2], "identifier"]
      else
        spec = extraction[definition[:column]&.to_sym]
        return nil unless spec && spec[:transform].nil? && spec[:path].to_s.end_with?(".reference")

        spec[:path].split(".")[0..-2] + ["identifier"]
      end
    end

    def element_match_filter(definition)
      definition[:element_match].map { |key, value| "@.#{key.to_json} == #{value.to_json}" }.join(" && ")
    end

    # --- :quantity ---------------------------------------------------------------

    # Observation.value-quantity のような数値の比較。値はカンマで OR、繰り返しで AND。
    # 読めない値はその値だけ捨てる(全部読めなければ絞り込み無しにはせず、何も当たらない)。
    #
    # definition が指す場所は 2 通りあり、両方を持つ(combo-value-quantity)なら OR になる:
    #   column + value_key  リソース直下の値(valueQuantity)。数値は抽出列、単位は content
    #   component           component[] の各要素の値。content を jsonpath で見る
    def quantity_fragment(scope, definition, clause)
      fragments = clause.values.filter_map do |value|
        quantity = parse_quantity(value)
        quantity && any_of(quantity_sides(definition, quantity))
      end
      return scope.none if fragments.empty?

      where_or(scope, fragments)
    end

    def quantity_sides(definition, quantity)
      sides = []
      sides << column_quantity_fragment(definition, quantity) if definition[:column]
      sides << component_fragment(definition[:component], quantity: quantity) if definition[:component]
      sides
    end

    def parse_quantity(value)
      match = value.match(QUANTITY_PATTERN)
      match && { operator: match[1] || "eq", number: match[2], system: match[3].presence, code: match[4].presence }
    end

    def column_quantity_fragment(definition, quantity)
      conditions = ["#{definition[:column]} #{QUANTITY_SQL_OPERATORS.fetch(quantity[:operator])} ?"]
      binds = [BigDecimal(quantity[:number])]

      # value_key は定義の定数(クライアント入力ではない)。
      field = ->(key) { "#{model.table_name}.content #>> '{#{definition[:value_key]},#{key}}'" }
      if quantity[:system]
        conditions << "#{field.call('system')} = ?"
        binds << quantity[:system]
        if quantity[:code]
          conditions << "#{field.call('code')} = ?"
          binds << quantity[:code]
        end
      elsif quantity[:code]
        # system 無しの `5.4||mg` は code か unit のどちらかに一致すればよい(仕様)。
        conditions << "(#{field.call('code')} = ? OR #{field.call('unit')} = ?)"
        binds.push(quantity[:code], quantity[:code])
      end

      ["(#{conditions.join(' AND ')})", binds]
    end

    # --- component[] (Observation) -------------------------------------------------

    # 「同じ component 要素が」コードと値の両方を満たすことを聞く(血圧の収縮期が 140 以上、
    # など)。要素をまたいだ一致では意味が変わるので、resource_tokens や抽出列ではなく
    # content の配列を jsonpath のフィルタで見る。token / quantity は片方だけでもよい。
    # spec は { array:, concept:, value: }(すべて定義の定数)。
    def component_fragment(spec, token: nil, quantity: nil)
      vars = {}
      conditions = []
      conditions << component_token_condition(spec, token, vars) if token
      conditions << component_quantity_condition(spec, quantity, vars) if quantity

      path = "$.#{spec[:array].to_json}[*] ? (#{conditions.join(' && ')})"
      sql = "jsonb_path_exists(#{model.table_name}.content, ?::jsonpath, ?::jsonb)"
      binds = [path, vars.to_json]

      # コードが system|code / code で決まるときは GIN の効く包含を先に掛ける。
      if (coding = token && token_coding(token))
        sql = "(#{model.table_name}.content @> ? AND #{sql})"
        binds.unshift({ spec[:array] => [{ spec[:concept] => { "coding" => [coding] } }] }.to_json)
      end
      [sql, binds]
    end

    def component_token_condition(spec, token, vars)
      system, separator, code = token.partition("|")
      condition =
        if separator.empty?
          vars["tc"] = token
          "@.\"code\" == $tc"
        elsif system.empty?
          vars["tc"] = code
          "@.\"code\" == $tc && !exists(@.\"system\")"
        elsif code.empty?
          vars["ts"] = system
          "@.\"system\" == $ts"
        else
          vars.merge!("ts" => system, "tc" => code)
          "@.\"system\" == $ts && @.\"code\" == $tc"
        end
      "exists(@.#{spec[:concept].to_json}.\"coding\"[*] ? (#{condition}))"
    end

    # The coding a token value pins down positively, for the containment
    # prefilter; nil for `|code`, whose "no system" part containment cannot say.
    def token_coding(token)
      system, separator, code = token.partition("|")
      return { "code" => token } if separator.empty?
      return nil if system.empty?

      code.empty? ? { "system" => system } : { "system" => system, "code" => code }
    end

    def component_quantity_condition(spec, quantity, vars)
      value = "@.#{spec[:value].to_json}"
      # 数値は QUANTITY_PATTERN を通った数字だけなので、JSON の数値としてそのまま渡せる
      # (BigDecimal#to_json は文字列になり、jsonpath の数値比較に掛からない)。
      vars["n"] = quantity[:number].include?(".") ? quantity[:number].to_f : quantity[:number].to_i
      conditions = ["#{value}.\"value\" #{QUANTITY_JSONPATH_OPERATORS.fetch(quantity[:operator])} $n"]

      if quantity[:system]
        vars["qs"] = quantity[:system]
        conditions << "#{value}.\"system\" == $qs"
      end
      if quantity[:code]
        vars["qc"] = quantity[:code]
        conditions << (quantity[:system] ? "#{value}.\"code\" == $qc" : "(#{value}.\"code\" == $qc || #{value}.\"unit\" == $qc)")
      end
      conditions.join(" && ")
    end

    # --- :composite ----------------------------------------------------------------

    # code-value-quantity=http://loinc.org|718-7$ge13 -- `$` で区切った値の組を、同じ
    # リソース(parts)または同じ component 要素(component)が満たすこと。カンマは組ごとの
    # OR、繰り返しは AND。両方を持つ定義(combo-*)はどちらかで当たればよい。
    #   parts      リソース直下の検索パラメータ名の組。それぞれの通常の検索を AND する
    #   component  component[] の 1 要素の中でコードと値を見る(component_fragment)
    # 読めない組は何も当てない(絞り込み無しにはしない)。
    def composite_fragment(scope, definition, clause)
      where_or(scope, clause.values.map do |value|
        parts = value.split("$", -1)
        parts.size == 2 && parts.none?(&:empty?) ? any_of(composite_sides(definition, parts)) : ["FALSE", []]
      end)
    end

    def composite_sides(definition, values)
      sides = []
      sides << parts_fragment(definition[:parts], values) if definition[:parts]
      if definition[:component] && (quantity = parse_quantity(values.last))
        sides << component_fragment(definition[:component], token: values.first, quantity: quantity)
      end
      sides
    end

    def parts_fragment(names, values)
      matching = names.zip(values).reduce(model.all) do |inner, (name, value)|
        part = SearchParams::Clause.new(name: name, modifier: nil, values: [value])
        apply_clause(inner, definition_for(name), part)
      end
      ["#{model.table_name}.id IN (#{matching.select(:id).to_sql})", []]
    end

    def any_of(fragments)
      return ["FALSE", []] if fragments.empty?

      ["(#{fragments.map(&:first).join(' OR ')})", fragments.flat_map(&:last)]
    end

    # --- :date / :datetime -------------------------------------------------------

    # Empty values are ignored; unreadable ones never get here (#rejections).
    def date_fragment(scope, definition, clause)
      fragments = clause.values.reject(&:blank?).filter_map { |v| date_value_fragment(definition, v) }
      where_or(scope, fragments)
    end

    def date_value_fragment(definition, value)
      prefix, date_str = split_date_prefix(value)
      return nil unless SUPPORTED_DATE_PREFIXES.include?(prefix)

      # ローカルタイムゾーンの補正を掛けるのは timestamp 列(:datetime)だけ。
      # `date` 型の列(生年月日など)はタイムゾーンを持たない日付そのもので、
      # ずらすと 1 日違いになる。
      interval = parse_date_interval(date_str, zoned: definition[:type] == :datetime)
      return nil unless interval

      if definition[:end_column]
        period_fragment(prefix, interval, definition[:column], definition[:end_column])
      else
        point_fragment(prefix, interval, definition[:column])
      end
    end

    def split_date_prefix(value)
      match = value.match(DATE_PREFIX_PATTERN)
      match ? [match[1], match[2]] : ["eq", value]
    end

    # Expands a FHIR date/dateTime value to the half-open interval [lo, hi) implied by
    # its precision, e.g. "2024" => [2024-01-01, 2025-01-01). lo/hi may be Date or Time;
    # ActiveRecord/pg compare either correctly against both `date` and `timestamp`
    # columns, so callers don't need to normalize further.
    #
    # zoned: the target column is a timestamp, so a value carrying no timezone is
    # interpreted in the server's local zone (Fhir::LocalTimeZone) per the search
    # spec -- otherwise "2026-08-18" would be compared as the UTC day and a JST
    # morning instant would fall into the previous one.
    def parse_date_interval(str, zoned: false)
      return nil unless str.match?(DATE_VALUE_PATTERN)

      case str
      when /\A\d{4}\z/
        day_interval(Date.new(str.to_i, 1, 1), { years: 1 }, zoned)
      when /\A\d{4}-\d{2}\z/
        year, month = str.split("-").map(&:to_i)
        day_interval(Date.new(year, month, 1), { months: 1 }, zoned)
      when /\A\d{4}-\d{2}-\d{2}\z/
        day_interval(Date.iso8601(str), { days: 1 }, zoned)
      else
        lo = parse_instant(str, zoned)
        [lo, lo + 1]
      end
    rescue ArgumentError, TypeError
      nil
    end

    # 日付精度の値。timestamp 列に当てるときはローカルタイムゾーンの 0 時から
    # 次の境界まで、date 列にはタイムゾーンを持たない Date のまま当てる。
    def day_interval(date, step, zoned)
      return [date, date.advance(step)] unless zoned

      lo = LocalTimeZone.zone.local(date.year, date.month, date.day)
      [lo, lo.advance(step)]
    end

    # dateTime 精度の値。TimeZone#parse はオフセット付きならそれを尊重し、無ければ
    # そのゾーンとみなすので、仕様どおりの解釈になる。
    def parse_instant(str, zoned)
      return Time.iso8601(str) unless zoned

      LocalTimeZone.zone.parse(str) || raise(ArgumentError, "unparseable dateTime: #{str}")
    end

    # sa/eb ask whether the value lies entirely after/before the search interval;
    # for an instant column that collapses to gt/lt of the interval bounds.
    def point_fragment(prefix, interval, column)
      lo, hi = interval
      case prefix
      when "eq" then ["#{column} >= ? AND #{column} < ?", [lo, hi]]
      when "ne" then ["(#{column} < ? OR #{column} >= ?)", [lo, hi]]
      when "ge" then ["#{column} >= ?", [lo]]
      when "gt", "sa" then ["#{column} >= ?", [hi]]
      when "le" then ["#{column} < ?", [hi]]
      when "lt", "eb" then ["#{column} < ?", [lo]]
      when "ap"
        ap_lo, ap_hi = approx_interval(interval)
        ["#{column} >= ? AND #{column} < ?", [ap_lo, ap_hi]]
      end
    end

    # Encounter.date: matches against [period.start, period.end), where a NULL end
    # means "still ongoing" (open interval) and a NULL start means unbounded in the
    # past. `eq` is spec-correct containment (the search interval must fully contain
    # the period), not overlap -- a client wanting overlap combines ge/le.
    def period_fragment(prefix, interval, start_column, end_column)
      lo, hi = interval
      case prefix
      when "eq"
        ["#{start_column} IS NOT NULL AND #{start_column} >= ? AND #{end_column} IS NOT NULL AND #{end_column} < ?", [lo, hi]]
      when "ne"
        ["(#{start_column} IS NULL OR #{start_column} < ? OR #{end_column} IS NULL OR #{end_column} >= ?)", [lo, hi]]
      when "ge"
        ["(#{end_column} IS NULL OR #{end_column} >= ?)", [lo]]
      when "gt"
        ["(#{end_column} IS NULL OR #{end_column} >= ?)", [hi]]
      when "le"
        ["(#{start_column} IS NULL OR #{start_column} < ?)", [hi]]
      when "lt"
        ["(#{start_column} IS NULL OR #{start_column} < ?)", [lo]]
      when "sa"
        # The period must start after the search interval ends; a NULL start
        # (unbounded past) can never be entirely after.
        ["#{start_column} IS NOT NULL AND #{start_column} >= ?", [hi]]
      when "eb"
        # The period must end before the search interval starts; a NULL end
        # (still ongoing) can never be entirely before.
        ["#{end_column} IS NOT NULL AND #{end_column} < ?", [lo]]
      when "ap"
        # Overlap with the widened interval (contrast with eq's containment).
        ap_lo, ap_hi = approx_interval(interval)
        ["(#{start_column} IS NULL OR #{start_column} < ?) AND (#{end_column} IS NULL OR #{end_column} >= ?)", [ap_hi, ap_lo]]
      end
    end

    # ap widens the value's implicit interval by ±10% of the distance between
    # now and the interval midpoint (the de-facto interpretation, per the spec's
    # own suggestion and HAPI's default): recent dates get a tight tolerance,
    # historic ones proportionally wider. Alternative (a fixed widening) was
    # rejected as arbitrary across time scales. Callers pin `now` in tests via
    # travel_to.
    def approx_interval(interval, now: Time.current)
      lo = interval.first.to_time
      hi = interval.last.to_time
      delta = (now - (lo + (hi - lo) / 2)).abs * 0.1
      [lo - delta, hi + delta]
    end

    # --- shared -----------------------------------------------------------------

    # ANDs one clause onto the scope, OR-joining its per-value SQL fragments. A
    # clause without any (all its values were empty) leaves the scope unchanged,
    # as the spec has empty parameters ignored.
    def where_or(scope, fragments)
      return scope if fragments.empty?

      sql = fragments.map(&:first).join(" OR ")
      binds = fragments.flat_map(&:last)
      scope.where(sql, *binds)
    end

    # --- sort / paging ------------------------------------------------------------

    # 値を持たない行は方向によらず末尾に置く(NULLS LAST)。Postgres の既定は
    # ASC が NULLS LAST・DESC が NULLS FIRST なので、そのままだと `_sort=-onset`
    # のような「新しい順」で発症日未設定のものが先頭に来てしまう。「値のあるものを
    # 並べ、無いものは後ろ」の方が一覧としては一貫している。
    def ordered(scope)
      clauses = sort_clauses
      return scope.order(:id) if clauses.empty?

      table = model.arel_table
      order = clauses.map do |column, direction|
        (direction == :desc ? table[column].desc : table[column].asc).nulls_last
      end
      # Append id as a stable tiebreaker so pagination is deterministic.
      order << table[:id].asc unless clauses.key?(:id)
      scope.order(order)
    end

    def sort_clauses
      raw = search_params.sort
      return {} if raw.blank?

      raw.to_s.split(",").each_with_object({}) do |token, clauses|
        token = token.strip
        next if token.blank?

        descending = token.start_with?("-")
        name = descending ? token[1..] : token
        column = sort_column(name)
        next unless column

        clauses[column] ||= descending ? :desc : :asc
      end
    end

    # Aliases sort like their canonical parameter (`_sort=patient` == `_sort=subject`).
    def sort_column(name)
      definition = definition_for(name)
      definition && definition[:column]&.to_sym
    end

    # _summary=count returns totals only, so record fetching is skipped but the
    # COUNT always runs -- even under _total=none, which would otherwise leave
    # the response empty of information.
    def count_only?
      search_params.summary == "count"
    end

    # _total=none skips the COUNT query (total becomes nil and Bundle.total is
    # omitted); _total=estimate is answered with the accurate count, which the
    # spec explicitly allows.
    def compute_total(scope)
      return scope.count if count_only?
      return nil if search_params.total_mode == "none"

      scope.count
    end

    def clamped_count
      QueryParam.clamp_count(search_params.count, default: DEFAULT_COUNT, max: MAX_COUNT)
    end

    def clamped_offset
      QueryParam.clamp_offset(search_params.offset)
    end
  end
end
