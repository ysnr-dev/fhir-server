module Fhir
  # GET /{Type}/$count-by -- 検索に当たったリソースを、検索パラメータの値ごとに数える
  # 型レベル operation(独自)。「担当者 × 種別ごとの未対応 Task の件数」「月別・診療科別の
  # 件数」のように、本文ではなく内訳の件数だけが欲しい場面で、該当を全件読まずに済ませる。
  #
  # 検索条件は通常の検索パラメータをそのまま受ける(コンパートメント文脈も検索と同じ)。
  # operation 固有のパラメータ:
  #   by             - 内訳の切り口にする検索パラメータ名。カンマ区切りで 2 つまで。必須。
  #                    使えるのは token(コードごと)、列を持つ reference(参照先ごと)、
  #                    date / datetime(期間ごと)、boolean。
  #   date-precision - date / datetime の丸め方。"month"(既定)/ "day" / "year"。
  #   timezone       - 日付を丸める日境界(±HH:MM)。既定はサーバーのローカルタイムゾーン。
  #   limit          - 返す群の上限(既定 1000、最大 5000)。件数の多い群から返す。
  #   min / max      - 群ごとの最小・最大を添える date / datetime の検索パラメータ名(1 つずつ)。
  #                    「最も古い未対応の Task の日付」を群ごとに取るのに使う。
  #
  # 応答は Parameters:
  #   parameter[].name = "group"  part: 切り口ごとの値(name は検索パラメータ名)と
  #                                 { name: "count", valueInteger }。値を持たないリソースの
  #                                 群は、その切り口の part が無い。min / max を指定すると
  #                                 { name: "min" | "max", valueDateTime | valueDate } が付く
  #                                 (群のどのリソースも値を持たなければ付かない)。
  #   parameter[].name = "total"  (valueInteger: 検索に当たったリソースの総数)
  #
  # 1 つのリソースが切り口の値を複数持つとき(コーディングが 2 つある code など)は、
  # それぞれの群に 1 件ずつ数える。そのため群の件数の合計は total を超えることがある。
  class CountBy
    OPERATION_PARAMS = %w[by date-precision timezone limit min max].freeze
    EXTREMES = { "min" => "MIN", "max" => "MAX" }.freeze
    TIMEZONE_PATTERN = /\A[+-]\d{2}:\d{2}\z/.freeze
    PRECISIONS = { "day" => "YYYY-MM-DD", "month" => "YYYY-MM", "year" => "YYYY" }.freeze
    MAX_KEYS = 2
    DEFAULT_LIMIT = 1000
    MAX_LIMIT = 5000

    # One grouping key: the SQL join it needs (or nil), the expressions to
    # GROUP BY, and how to turn the grouped values back into a Parameters part.
    Key = Struct.new(:name, :join, :expressions, :part, keyword_init: true)

    def self.call(resource_type, query_string, context: nil, handling: nil)
      new(resource_type, query_string, context: context, handling: handling).call
    end

    def initialize(resource_type, query_string, context:, handling:)
      @resource_type = resource_type
      @all_clauses = SearchParams.parse(query_string.to_s).clauses
      @context = context
      @handling = handling
    end

    def call
      names = all_clauses.select { |c| c.name == "by" }.flat_map(&:values).map(&:strip).reject(&:blank?)
      return invalid("by is required") if names.empty?
      return invalid("by takes at most #{MAX_KEYS} search parameters") if names.size > MAX_KEYS
      return invalid("by must not repeat a search parameter") if names.uniq.size != names.size
      return invalid("timezone must be +HH:MM or -HH:MM") unless timezone_raw.match?(TIMEZONE_PATTERN)
      return invalid("date-precision must be one of #{PRECISIONS.keys.join(', ')}") unless PRECISIONS.key?(precision)

      keys = names.each_with_index.map { |name, index| key_for(name, index) }
      unknown = names.zip(keys).filter_map { |name, key| name unless key }
      if unknown.any?
        return invalid("by '#{unknown.join(', ')}' cannot be counted by for #{resource_type} " \
                       "(needs a token, a column-backed reference, a date or a boolean search parameter)")
      end

      extremes = EXTREMES.keys.filter_map { |name| operation_param(name) && [name, extreme_for(name)] }
      unknown = extremes.filter_map { |name, extreme| "#{name} '#{operation_param(name)}'" unless extreme }
      if unknown.any?
        return invalid("#{unknown.join(', ')} must name a date search parameter of #{resource_type}")
      end

      if handling == "strict"
        unsupported = searcher.unsupported_clause_names
        if unsupported.any?
          return invalid("Unsupported search parameter(s): #{unsupported.join(', ')} " \
                         "(rejected because handling=strict was requested)")
        end
      end

      rejection = Operation.search_rejection(searcher)
      return rejection if rejection

      Operation::Result.new(status: :ok, resource: parameters(keys, extremes.map(&:last)))
    end

    private

    attr_reader :resource_type, :all_clauses, :context, :handling

    def searcher
      @searcher ||= begin
        search_clauses = all_clauses.reject { |c| OPERATION_PARAMS.include?(c.name) }
        Search.new(resource_type, SearchParams.new(search_clauses), context: context)
      end
    end

    def operation_param(name)
      all_clauses.find { |c| c.name == name }&.values&.first.presence
    end

    def precision
      operation_param("date-precision") || "month"
    end

    def timezone_raw
      operation_param("timezone") || LocalTimeZone.zone.now.formatted_offset
    end

    def limit
      QueryParam.clamp_count(operation_param("limit"), default: DEFAULT_LIMIT, max: MAX_LIMIT)
    end

    def model
      @model ||= ResourceRegistry.entry_for(resource_type).fetch(:model)
    end

    def table
      model.quoted_table_name
    end

    def column(name)
      "#{table}.#{model.connection.quote_column_name(name)}"
    end

    # Every identifier in the SQL comes from the registry (column and canonical
    # parameter names) or is validated above (precision, timezone); the
    # client's `by` value only selects among them.
    def key_for(name, index)
      definition = searcher.definition_for(name)
      return nil unless definition && definition[:component].nil?

      case definition[:type]
      when :token, :token_or_text then token_key(name, definition, index)
      when :reference then definition[:column] && reference_key(name, definition)
      when :date, :datetime then definition[:column] && date_key(name, definition)
      when :boolean then definition[:column] && boolean_key(name, definition)
      end
    end

    # A LEFT JOIN so resources without a value form their own group. _id is the
    # one token with no rows to join (and one group per resource says nothing).
    def token_key(name, definition, index)
      return nil if definition[:backing] == :column

      conn = model.connection
      tokens = "count_by_tokens#{index}"
      join = "LEFT JOIN resource_tokens AS #{tokens} ON #{tokens}.resource_type = #{conn.quote(resource_type)} " \
             "AND #{tokens}.resource_id = #{table}.id " \
             "AND #{tokens}.param_name = #{conn.quote(searcher.canonical_name(name))}"
      Key.new(
        name: name, join: join, expressions: ["#{tokens}.system", "#{tokens}.code"],
        part: lambda do |system, code|
          code && { "name" => name, "valueCoding" => { "system" => system, "code" => code }.compact }
        end
      )
    end

    def reference_key(name, definition)
      Key.new(
        name: name, expressions: [column(definition[:column])],
        part: ->(reference) { reference && { "name" => name, "valueReference" => { "reference" => reference } } }
      )
    end

    def boolean_key(name, definition)
      Key.new(
        name: name, expressions: [column(definition[:column])],
        part: ->(value) { value.nil? ? nil : { "name" => name, "valueBoolean" => value } }
      )
    end

    # datetime は UTC で保存されているので、ローカルの日付に直してから丸める
    # (Fhir::DistinctDates と同じ)。date 型の列はもとから日単位。
    def date_key(name, definition)
      value = column(definition[:column])
      value = "(#{value} + interval '#{timezone_offset_minutes} minutes')" if definition[:type] == :datetime
      Key.new(
        name: name, expressions: ["to_char(#{value}, '#{PRECISIONS.fetch(precision)}')"],
        part: ->(period) { period && { "name" => name, "valueString" => period } }
      )
    end

    # MIN / MAX over a date column: the SQL aggregate and the Parameters part
    # for its value (absent when no resource in the group carries one).
    def extreme_for(name)
      definition = searcher.definition_for(operation_param(name))
      return nil unless definition && %i[date datetime].include?(definition[:type]) && definition[:column]

      value_key = definition[:type] == :datetime ? "valueDateTime" : "valueDate"
      { sql: "#{EXTREMES.fetch(name)}(#{column(definition[:column])})",
        part: lambda do |value|
          value && { "name" => name, value_key => value.respond_to?(:utc) ? value.utc.iso8601 : value.to_s }
        end }
    end

    def timezone_offset_minutes
      sign = timezone_raw[0] == "-" ? -1 : 1
      hours, minutes = timezone_raw[1..].split(":").map(&:to_i)
      sign * (hours * 60 + minutes)
    end

    def parameters(keys, extremes)
      scope = searcher.filtered_scope
      groups = grouped_counts(scope, keys, extremes).map do |values, count, extreme_values|
        parts = keys.filter_map { |key| key.part.call(*values.shift(key.expressions.size)) }
        parts << { "name" => "count", "valueInteger" => count }
        parts.concat(extremes.zip(extreme_values).filter_map { |extreme, value| extreme[:part].call(value) })
        { "name" => "group", "part" => parts }
      end
      { "resourceType" => "Parameters",
        "parameter" => groups + [{ "name" => "total", "valueInteger" => scope.count }] }
    end

    # COUNT(DISTINCT id): a resource is counted once per group even when two
    # joined token rows land it in the same one (the same code under a repeated
    # coding).
    def grouped_counts(scope, keys, extremes)
      expressions = keys.flat_map(&:expressions)
      counted = "COUNT(DISTINCT #{table}.id)"
      keys.filter_map(&:join).reduce(scope) { |joined, join| joined.joins(join) }
          .group(*expressions.map { |expression| Arel.sql(expression) })
          .order(Arel.sql("#{counted} DESC"), *expressions.map { |expression| Arel.sql(expression) })
          .limit(limit)
          .pluck(*expressions.map { |expression| Arel.sql(expression) }, Arel.sql(counted),
                 *extremes.map { |extreme| Arel.sql(extreme[:sql]) })
          .map { |row| [row[0, expressions.size], row[expressions.size], row[(expressions.size + 1)..]] }
    end

    def invalid(diagnostics)
      Operation::Result.failure(:bad_request, Fhir::OperationOutcome.error("invalid", diagnostics))
    end
  end
end
