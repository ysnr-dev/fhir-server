require "bigdecimal"
require "bigdecimal/util"

module Fhir
  module FhirPath
    # Walks the AST produced by Parser. A collection is an Array whose items
    # are either Node (something inside the JSON) or plain Ruby values
    # (String / Integer / BigDecimal / true / false / Temporal) computed by
    # the expression.
    #
    # Every place where FHIRPath defines an error (comparing collections,
    # arithmetic on non-numbers, ...) or where JSON without types leaves the
    # answer open raises Unsupported instead of picking a value.
    class Evaluator
      ENVIRONMENT = {
        "ucum" => "http://unitsofmeasure.org",
        "sct" => "http://snomed.info/sct",
        "loinc" => "http://loinc.org"
      }.freeze
      VALUE_SET_PREFIX = "vs-".freeze
      EXTENSION_PREFIX = "ext-".freeze
      TEMPORAL_TYPES = %w[date dateTime instant time].freeze
      # repeat() on a projection that keeps producing new values would never
      # terminate; real resources stay far below this.
      REPEAT_LIMIT = 100_000

      def initialize(context, resource, root_resource)
        @context = context
        @resource = resource
        @root_resource = root_resource
      end

      def run(ast)
        evaluate(ast, @context, nil)
      end

      private

      # `this` is the single item the expression is being evaluated for
      # ($this); `index` is $index inside where/select/all/exists/repeat.
      def evaluate(ast, this, index)
        case ast[0]
        when :lit then [ast[1]]
        when :empty then []
        when :this then [this]
        when :index then index.nil? ? unsupported("$index is only defined inside an iteration") : [index]
        when :env then environment(ast[1])
        when :ident then root_step(this, ast[1])
        when :member then evaluate(ast[1], this, index).flat_map { |item| member(item, ast[2]) }
        when :call then call(ast, this, index)
        when :at then index_into(ast, this, index)
        when :neg then negate(evaluate(ast[1], this, index))
        when :bin then binary(ast, this, index)
        when :type then type_operator(ast[1], evaluate(ast[2], this, index), ast[3])
        else unsupported("Unknown syntax node #{ast[0]}")
        end
      end

      def unsupported(message)
        raise Unsupported, message
      end

      # --- navigation ------------------------------------------------------

      def member(item, name)
        item.is_a?(Node) ? item.member(name) : []
      end

      # The first step of a path. A capitalized name is a type name
      # (`Patient.name`): the context itself if it is that resource type,
      # empty otherwise.
      def root_step(item, name)
        return member(item, name) unless name.match?(/\A[A-Z]/)

        hash = item.is_a?(Node) && item.complex? ? item.value : nil
        resource_type = hash && hash["resourceType"]
        # A datatype name (`Quantity.value`) cannot be checked against an
        # untyped element.
        unsupported("Cannot test the context against type #{name}") unless resource_type.is_a?(String)

        Types.match?(item, Types.normalize(nil, name)) ? [item] : []
      end

      def environment(name)
        case name
        when "resource" then [@resource]
        when "rootResource" then [@root_resource]
        when "context" then [@context]
        else
          return [ENVIRONMENT[name]] if ENVIRONMENT.key?(name)
          return ["http://hl7.org/fhir/ValueSet/#{name.delete_prefix(VALUE_SET_PREFIX)}"] if name.start_with?(VALUE_SET_PREFIX)
          if name.start_with?(EXTENSION_PREFIX)
            return ["http://hl7.org/fhir/StructureDefinition/#{name.delete_prefix(EXTENSION_PREFIX)}"]
          end

          unsupported("Environment variable %#{name} is not supported")
        end
      end

      def index_into(ast, this, index)
        collection = evaluate(ast[1], this, index)
        position = integer(evaluate(ast[2], this, index), "indexer")
        return [] if position.nil? || position.negative?

        collection[position, 1] || []
      end

      # --- value helpers ---------------------------------------------------

      def scalar(item)
        item.is_a?(Node) ? item.scalar : item
      end

      def boolean?(value)
        value == true || value == false
      end

      def numeric?(value)
        value.is_a?(Integer) || value.is_a?(BigDecimal)
      end

      # The single value of a collection: nil when empty, Unsupported when
      # there are several (FHIRPath: error) or it is a complex element.
      def singleton(collection, what)
        return nil if collection.empty?
        unsupported("#{what} requires a single value, got #{collection.size}") if collection.size > 1

        value = scalar(collection.first)
        unsupported("#{what} cannot be applied to a complex element") if value.is_a?(Hash)
        unsupported("#{what} cannot be applied to a primitive without a value") if value.nil?
        value
      end

      def string(collection, what)
        value = singleton(collection, what)
        return nil if value.nil?
        unsupported("#{what} requires a string") unless value.is_a?(String)

        value
      end

      def integer(collection, what)
        value = singleton(collection, what)
        return nil if value.nil?
        unsupported("#{what} requires an integer") unless value.is_a?(Integer)

        value
      end

      # Singleton evaluation of a collection as a boolean: nil = empty. Per
      # FHIRPath a single non-boolean item counts as true.
      def truth(collection)
        return nil if collection.empty?
        unsupported("Expected a single boolean, got #{collection.size} items") if collection.size > 1

        value = scalar(collection.first)
        boolean?(value) ? value : true
      end

      def wrap_boolean(value)
        value.nil? ? [] : [value]
      end

      # --- operators -------------------------------------------------------

      def binary(ast, this, index)
        operator = ast[1]
        left = evaluate(ast[2], this, index)
        # and / or / implies decide without the right side when the left
        # side already fixes the answer; besides speed this lets
        # `x.empty() or <something undecidable>` still be answered.
        case operator
        when "and" then return [false] if truth(left) == false
        when "or" then return [true] if truth(left) == true
        when "implies" then return [true] if truth(left) == false
        end
        right = evaluate(ast[3], this, index)

        case operator
        when "and", "or", "xor", "implies" then wrap_boolean(logic(operator, truth(left), truth(right)))
        when "=" then wrap_boolean(collections_equal(left, right))
        when "!=" then wrap_boolean(invert(collections_equal(left, right)))
        when "~" then [collections_equivalent(left, right)]
        when "!~" then [!collections_equivalent(left, right)]
        when "<", "<=", ">", ">=" then wrap_boolean(ordering(operator, left, right))
        when "|" then distinct(left + right)
        when "in" then membership(left, right)
        when "contains" then membership(right, left)
        when "&" then [concatenation_operand(left) + concatenation_operand(right)]
        else arithmetic(operator, left, right)
        end
      end

      def invert(value)
        value.nil? ? nil : !value
      end

      # Three-valued logic; nil is the empty collection ("unknown").
      def logic(operator, left, right)
        case operator
        when "and"
          return false if left == false || right == false

          left.nil? || right.nil? ? nil : true
        when "or"
          return true if left == true || right == true

          left.nil? || right.nil? ? nil : false
        when "xor"
          left.nil? || right.nil? ? nil : left != right
        when "implies"
          return true if left == false || right == true

          left.nil? || right.nil? ? nil : false
        end
      end

      def membership(element, collection)
        return [] if element.empty?
        unsupported("in/contains requires a single value on the element side") if element.size > 1

        [collection.any? { |item| equal(item, element.first) == true }]
      end

      def concatenation_operand(collection)
        return "" if collection.empty?

        string(collection, "&")
      end

      def negate(collection)
        value = singleton(collection, "Unary minus")
        return [] if value.nil?
        unsupported("Unary minus requires a number") unless numeric?(value)

        [-value]
      end

      def arithmetic(operator, left, right)
        a = singleton(left, operator)
        b = singleton(right, operator)
        return [] if a.nil? || b.nil?
        return [a + b] if operator == "+" && a.is_a?(String) && b.is_a?(String)
        # Date arithmetic needs quantity literals, which are not supported.
        unsupported("#{operator} requires two numbers") unless numeric?(a) && numeric?(b)

        case operator
        when "+" then [a + b]
        when "-" then [a - b]
        when "*" then [a * b]
        when "/" then b.zero? ? [] : [a.to_d / b.to_d]
        when "div" then b.zero? ? [] : [(a.to_d / b.to_d).fix.to_i]
        when "mod" then b.zero? ? [] : [a.remainder(b)]
        else unsupported("Operator #{operator} is not supported")
        end
      end

      def type_operator(operator, collection, type)
        return [] if collection.empty?
        unsupported("#{operator} requires a single value, got #{collection.size}") if collection.size > 1

        matched = Types.match?(collection.first, type)
        operator == "is" ? [matched] : (matched ? collection : [])
      end

      # --- equality --------------------------------------------------------

      # `=` on collections: nil (empty) if either side is empty or a pair is
      # incomparable (dates of different precision).
      def collections_equal(left, right)
        return nil if left.empty? || right.empty?
        return false unless left.size == right.size

        result = true
        left.each_with_index do |item, i|
          case equal(item, right[i])
          when false then return false
          when nil then result = nil
          end
        end
        result
      end

      # `=` on two items: true / false / nil.
      def equal(left, right)
        a = scalar(left)
        b = scalar(right)
        if a.nil? || b.nil?
          # A primitive that exists only as extensions: whether it "equals"
          # anything is not something invariants should hinge on.
          unsupported("Cannot compare a primitive that has no value")
        elsif a.is_a?(Hash) || b.is_a?(Hash)
          a.is_a?(Hash) && b.is_a?(Hash) && deep_equal(a, b)
        elsif numeric?(a) || numeric?(b)
          numeric?(a) && numeric?(b) && a == b
        elsif boolean?(a) || boolean?(b)
          a == b
        elsif a.is_a?(Temporal) || b.is_a?(Temporal)
          temporal_equal(left, right)
        else
          strings_equal(left, right)
        end
      end

      def temporal_equal(left, right)
        a = as_temporal(left)
        b = as_temporal(right)
        # A date literal against something that is not a date (a string
        # literal, or a JSON string that is not date-shaped) is simply false.
        return false if a.nil? || b.nil? || a.kind != b.kind

        order = a.compare(b)
        order&.zero?
      end

      def as_temporal(item)
        value = scalar(item)
        return value if value.is_a?(Temporal)

        item.is_a?(Node) ? json_temporal(item) : nil
      end

      # The date/time reading of a JSON string, unless its type is known and
      # is not a date/time type.
      def json_temporal(node)
        return nil if node.type && TEMPORAL_TYPES.exclude?(node.type)

        Temporal.from_json(node.value)
      end

      def known_temporal?(node)
        TEMPORAL_TYPES.include?(node.type)
      end

      def strings_equal(left, right)
        a = scalar(left)
        b = scalar(right)
        return true if a == b
        # A string literal fixes the comparison as a string comparison.
        return false unless left.is_a?(Node) && right.is_a?(Node)

        json_strings_equal(a, b, json_temporal(left), json_temporal(right),
                           certain: known_temporal?(left) && known_temporal?(right))
      end

      # Two different JSON strings. If both are date-shaped they might be
      # dateTimes (equal across timezones, or incomparable by precision) or
      # just strings (unequal); answer only when both readings agree.
      def json_strings_equal(_first, _second, first_temporal, second_temporal, certain: false)
        return false if first_temporal.nil? || second_temporal.nil? || first_temporal.kind != second_temporal.kind

        order = first_temporal.compare(second_temporal)
        return order&.zero? if certain
        return false if order && order.nonzero?

        unsupported("Cannot tell whether date-shaped strings are dates or plain strings")
      end

      # Complex values are equal when all their children are equal. Children
      # are JSON, so the same string rule applies to leaf strings.
      def deep_equal(left, right)
        if left.is_a?(Hash) && right.is_a?(Hash)
          left.size == right.size && left.all? { |key, value| right.key?(key) && deep_equal(value, right[key]) }
        elsif left.is_a?(Array) && right.is_a?(Array)
          left.size == right.size && left.each_with_index.all? { |value, i| deep_equal(value, right[i]) }
        elsif left.is_a?(String) && right.is_a?(String)
          left == right || json_strings_equal(left, right, Temporal.from_json(left), Temporal.from_json(right))
        else
          left == right
        end
      end

      # `~`: both empty is true; order does not matter; strings compare
      # case- and whitespace-insensitively.
      def collections_equivalent(left, right)
        return false unless left.size == right.size

        remaining = right.dup
        left.all? do |item|
          position = remaining.index { |candidate| equivalent(item, candidate) }
          position && remaining.delete_at(position)
        end
      end

      def equivalent(left, right)
        a = scalar(left)
        b = scalar(right)
        if a.nil? || b.nil?
          unsupported("Cannot compare a primitive that has no value")
        elsif a.is_a?(Hash) || b.is_a?(Hash)
          return false unless a.is_a?(Hash) && b.is_a?(Hash)
          return true if a == b

          # Equivalence of complex values recurses with per-type rules
          # (case-insensitive strings, decimal precision) that need types.
          unsupported("Equivalence of differing complex values is not supported")
        elsif numeric?(a) || numeric?(b)
          numeric?(a) && numeric?(b) && numbers_equivalent(a, b)
        elsif boolean?(a) || boolean?(b)
          a == b
        elsif a.is_a?(Temporal) || b.is_a?(Temporal)
          temporal_equal(left, right) == true
        else
          strings_equivalent(left, right)
        end
      end

      # Decimal equivalence rounds to the precision of the less precise
      # operand, i.e. it depends on trailing zeros ("1.0" vs "1.00") that
      # neither BigDecimal nor a parsed JSON Float keeps.
      def numbers_equivalent(first, second)
        return true if first == second
        return false if first.is_a?(Integer) && second.is_a?(Integer)

        unsupported("Equivalence of differing decimals depends on their written precision")
      end

      def strings_equivalent(left, right)
        a = normalize_string(scalar(left))
        b = normalize_string(scalar(right))
        return true if a == b
        return false unless left.is_a?(Node) && right.is_a?(Node)

        first = json_temporal(left)
        second = json_temporal(right)
        return false if first.nil? || second.nil? || first.kind != second.kind

        order = first.compare(second)
        return false if order && order.nonzero?
        # Same instant written differently: equivalent as dates. Differing
        # precision (order nil) is "not equivalent" as dates too.
        return !order.nil? if known_temporal?(left) && known_temporal?(right)

        unsupported("Cannot tell whether date-shaped strings are dates or plain strings")
      end

      def normalize_string(value)
        value.downcase.split.join(" ")
      end

      # --- ordering --------------------------------------------------------

      def ordering(operator, left, right)
        return nil if left.empty? || right.empty?
        unsupported("#{operator} requires single values") if left.size > 1 || right.size > 1

        order = compare(left.first, right.first)
        return nil if order.nil?

        case operator
        when "<" then order.negative?
        when "<=" then order <= 0
        when ">" then order.positive?
        else order >= 0
        end
      end

      # -1 / 0 / 1, nil when FHIRPath says the comparison is empty.
      def compare(left, right)
        a = scalar(left)
        b = scalar(right)
        if numeric?(a) && numeric?(b)
          a <=> b
        elsif a.is_a?(Temporal) || b.is_a?(Temporal)
          compare_temporals(as_temporal(left), as_temporal(right))
        elsif a.is_a?(String) && b.is_a?(String)
          compare_strings(left, right)
        elsif a.is_a?(Hash) && b.is_a?(Hash)
          compare_quantities(a, b)
        else
          unsupported("Cannot order #{describe(a)} against #{describe(b)}")
        end
      end

      # Quantities (rng-2 `low <= high`) are ordered only when both state the
      # same coded unit, so no UCUM conversion is needed, and neither carries
      # a comparator ("<5" has no single value to order by).
      def compare_quantities(first, second)
        comparable = [first, second].all? do |quantity|
          quantity["value"].is_a?(Numeric) && quantity["system"].is_a?(String) &&
            quantity["code"].is_a?(String) && !quantity.key?("comparator")
        end
        comparable &&= first["system"] == second["system"] && first["code"] == second["code"]
        unsupported("Cannot order quantities without identical coded units") unless comparable

        BigDecimal(first["value"].to_s) <=> BigDecimal(second["value"].to_s)
      end

      def compare_temporals(first, second)
        unsupported("Cannot order a date/time against a non-date value") if first.nil? || second.nil?

        first.compare(second)
      end

      # Two JSON strings that are both date-shaped are ordered as dates:
      # that is what period-style invariants (per-1 `start <= end`) mean, and
      # an ordering comparison between free-text strings that merely look
      # like dates is not something FHIR invariants do.
      def compare_strings(left, right)
        a = scalar(left)
        b = scalar(right)
        return a <=> b unless left.is_a?(Node) && right.is_a?(Node)

        first = json_temporal(left)
        second = json_temporal(right)
        return first.compare(second) if first && second
        return a <=> b if first.nil? && second.nil?

        unsupported("Cannot order a date-shaped string against a plain string")
      end

      def describe(value)
        value.is_a?(Hash) ? "a complex element" : value.class.name
      end

      # --- collections -----------------------------------------------------

      def distinct(collection)
        collection.each_with_object([]) do |item, result|
          result << item unless result.any? { |seen| equal(seen, item) == true }
        end
      end

      def includes?(collection, item)
        collection.any? { |candidate| equal(candidate, item) == true }
      end

      # --- functions -------------------------------------------------------

      def call(ast, this, index)
        input = ast[1] ? evaluate(ast[1], this, index) : [this]
        send(ast[2], input, ast[3], this, index)
      end

      def argument(arguments, position, this, index)
        evaluate(arguments[position], this, index)
      end

      def filter(input, criteria)
        input.each_with_index.select { |item, i| truth(evaluate(criteria, item, i)) == true }.map(&:first)
      end

      def fn_empty(input, *)
        [input.empty?]
      end

      def fn_exists(input, arguments, *)
        [(arguments.empty? ? input : filter(input, arguments[0])).any?]
      end

      # FHIRPath: true when the criteria is true for every item; an item for
      # which it is empty counts as not true.
      def fn_all(input, arguments, *)
        [input.each_with_index.all? { |item, i| truth(evaluate(arguments[0], item, i)) == true }]
      end

      def booleans(input, function)
        input.map do |item|
          value = scalar(item)
          boolean?(value) ? value : unsupported("#{function}() requires booleans")
        end
      end

      def fn_allTrue(input, *)
        [booleans(input, "allTrue").all?]
      end

      def fn_anyTrue(input, *)
        [booleans(input, "anyTrue").any?]
      end

      def fn_allFalse(input, *)
        [booleans(input, "allFalse").none?]
      end

      def fn_anyFalse(input, *)
        [booleans(input, "anyFalse").include?(false)]
      end

      def fn_not(input, *)
        wrap_boolean(invert(truth(input)))
      end

      def fn_count(input, *)
        [input.size]
      end

      def fn_distinct(input, *)
        distinct(input)
      end

      def fn_isDistinct(input, *)
        [distinct(input).size == input.size]
      end

      def fn_where(input, arguments, *)
        filter(input, arguments[0])
      end

      def fn_select(input, arguments, *)
        input.each_with_index.flat_map { |item, i| evaluate(arguments[0], item, i) }
      end

      def fn_repeat(input, arguments, *)
        result = []
        queue = input.dup
        until queue.empty?
          evaluate(arguments[0], queue.shift, nil).each do |item|
            next if result.any? { |seen| same?(seen, item) }

            unsupported("repeat() produced too many items") if result.size >= REPEAT_LIMIT
            result << item
            queue << item
          end
        end
        result
      end

      # Identity for elements (two distinct but equal elements are both
      # kept, like descendants()); value equality for computed values.
      def same?(first, second)
        if first.is_a?(Node) && second.is_a?(Node)
          first.value.equal?(second.value) && first.ext.equal?(second.ext)
        elsif first.is_a?(Node) || second.is_a?(Node)
          false
        else
          first == second
        end
      end

      def fn_first(input, *)
        input.first(1)
      end

      def fn_last(input, *)
        input.last(1)
      end

      def fn_tail(input, *)
        input.drop(1)
      end

      def fn_skip(input, arguments, this, index)
        count = integer(argument(arguments, 0, this, index), "skip()")
        count.nil? ? [] : input.drop([count, 0].max)
      end

      def fn_take(input, arguments, this, index)
        count = integer(argument(arguments, 0, this, index), "take()")
        count.nil? ? [] : input.first([count, 0].max)
      end

      def fn_single(input, *)
        unsupported("single() on a collection of #{input.size} items") if input.size > 1

        input
      end

      def fn_union(input, arguments, this, index)
        distinct(input + argument(arguments, 0, this, index))
      end

      def fn_combine(input, arguments, this, index)
        input + argument(arguments, 0, this, index)
      end

      def fn_intersect(input, arguments, this, index)
        other = argument(arguments, 0, this, index)
        distinct(input.select { |item| includes?(other, item) })
      end

      def fn_exclude(input, arguments, this, index)
        other = argument(arguments, 0, this, index)
        input.reject { |item| includes?(other, item) }
      end

      def fn_subsetOf(input, arguments, this, index)
        other = argument(arguments, 0, this, index)
        [input.all? { |item| includes?(other, item) }]
      end

      def fn_supersetOf(input, arguments, this, index)
        other = argument(arguments, 0, this, index)
        [other.all? { |item| includes?(input, item) }]
      end

      # iif(criterion, true-result [, otherwise-result]); only the chosen
      # branch is evaluated.
      def fn_iif(input, arguments, _this, index)
        return [] if input.empty?
        unsupported("iif() on a collection of #{input.size} items") if input.size > 1

        focus = input.first
        branch = truth(evaluate(arguments[0], focus, index)) == true ? arguments[1] : arguments[2]
        branch ? evaluate(branch, focus, index) : []
      end

      def fn_hasValue(input, *)
        return [false] unless input.size == 1

        value = scalar(input.first)
        [!value.nil? && !value.is_a?(Hash)]
      end

      def fn_children(input, *)
        input.flat_map { |item| item.is_a?(Node) ? item.children : [] }
      end

      def fn_descendants(input, *)
        input.flat_map { |item| item.is_a?(Node) ? item.descendants : [] }
      end

      def fn_ofType(input, arguments, *)
        input.select { |item| Types.match?(item, arguments[0]) }
      end

      def fn_is(input, arguments, *)
        type_operator("is", input, arguments[0])
      end

      # The function form of `as` is used on collections by R4 invariants
      # (dom-3: `descendants().as(canonical)`), where the reference
      # implementation filters like ofType().
      def fn_as(input, arguments, *)
        fn_ofType(input, arguments)
      end

      def fn_toString(input, *)
        return [] if input.empty?
        unsupported("toString() on a collection of #{input.size} items") if input.size > 1

        item = input.first
        value = scalar(item)
        case value
        when String then [value]
        when Integer, true, false then [value.to_s]
        when BigDecimal then [decimal_string(item, value)]
        when Temporal then [value.to_s]
        else unsupported("toString() is not supported for #{describe(value)}")
        end
      end

      # FHIR decimals keep their written form ("1.0", "1e2"), which a parsed
      # JSON Float has lost. The Float's own text is the written form except
      # when exponents are involved, so those are not answered.
      def decimal_string(item, value)
        raw = item.is_a?(Node) ? item.value : value
        text = raw.is_a?(Float) ? raw.to_s : raw.to_s("F")
        unsupported("toString() of a decimal in exponent notation") if text.match?(/e/i)

        text
      end

      def fn_toInteger(input, *)
        value = conversion_input(input, "toInteger()")
        case value
        when Integer then [value]
        when true then [1]
        when false then [0]
        when String then value.match?(/\A[+-]?\d+\z/) ? [value.to_i] : []
        else []
        end
      end

      def fn_toDecimal(input, *)
        value = conversion_input(input, "toDecimal()")
        case value
        when Integer, BigDecimal then [value.to_d]
        when true then [BigDecimal(1)]
        when false then [BigDecimal(0)]
        when String then value.match?(/\A[+-]?\d+(\.\d+)?\z/) ? [BigDecimal(value)] : []
        else []
        end
      end

      def conversion_input(input, function)
        return nil if input.empty?
        unsupported("#{function} on a collection of #{input.size} items") if input.size > 1

        scalar(input.first)
      end

      def fn_length(input, *)
        value = string(input, "length()")
        value.nil? ? [] : [value.length]
      end

      # Shared shape of the string functions: empty input or empty argument
      # gives empty.
      def with_strings(function, input, arguments, this, index)
        value = string(input, "#{function}()")
        return [] if value.nil?

        parameters = arguments.each_index.map do |i|
          string(argument(arguments, i, this, index), "#{function}() argument")
        end
        return [] if parameters.any?(&:nil?)

        [yield(value, *parameters)]
      end

      def fn_startsWith(input, arguments, this, index)
        with_strings("startsWith", input, arguments, this, index) { |value, prefix| value.start_with?(prefix) }
      end

      def fn_endsWith(input, arguments, this, index)
        with_strings("endsWith", input, arguments, this, index) { |value, suffix| value.end_with?(suffix) }
      end

      def fn_contains(input, arguments, this, index)
        with_strings("contains", input, arguments, this, index) { |value, part| value.include?(part) }
      end

      def fn_indexOf(input, arguments, this, index)
        with_strings("indexOf", input, arguments, this, index) { |value, part| value.index(part) || -1 }
      end

      # Partial match (the regex may match anywhere in the string), which is
      # what the FHIRPath specification defines for matches().
      def fn_matches(input, arguments, this, index)
        with_strings("matches", input, arguments, this, index) do |value, pattern|
          Regex.compile(pattern).match?(value)
        end
      end

      def fn_replaceMatches(input, arguments, this, index)
        with_strings("replaceMatches", input, arguments, this, index) do |value, pattern, substitution|
          # Group references use different syntax in each engine ($1 vs \1).
          unsupported("replaceMatches() with group references") if substitution.match?(/[$\\]/)

          value.gsub(Regex.compile(pattern)) { substitution }
        end
      end

      def fn_replace(input, arguments, this, index)
        with_strings("replace", input, arguments, this, index) do |value, pattern, substitution|
          # Replacing the empty string has engine-specific behaviour.
          unsupported("replace() of an empty pattern") if pattern.empty?

          value.gsub(pattern) { substitution }
        end
      end

      def fn_substring(input, arguments, this, index)
        value = string(input, "substring()")
        start = integer(argument(arguments, 0, this, index), "substring() start")
        return [] if value.nil? || start.nil? || start.negative? || start >= value.length
        return [value[start..]] if arguments.size == 1

        length = integer(argument(arguments, 1, this, index), "substring() length")
        length.nil? ? [value[start..]] : [value[start, [length, 0].max]]
      end

      def fn_upper(input, *)
        value = string(input, "upper()")
        value.nil? ? [] : [value.upcase]
      end

      def fn_lower(input, *)
        value = string(input, "lower()")
        value.nil? ? [] : [value.downcase]
      end

      def fn_trim(input, *)
        value = string(input, "trim()")
        value.nil? ? [] : [value.strip]
      end

      # FHIR-specific sugar for `extension.where(url = <url>)`.
      def fn_extension(input, arguments, this, index)
        url = string(argument(arguments, 0, this, index), "extension() argument")
        return [] if url.nil?

        input.flat_map { |item| member(item, "extension") }.select do |extension|
          extension.complex? && extension.value["url"] == url
        end
      end

      # trace() exists for debugging; it returns its input unchanged.
      def fn_trace(input, *)
        input
      end

      def fn_today(*)
        [Temporal.today(LocalTimeZone.zone.today)]
      end

      def fn_now(*)
        [Temporal.now(LocalTimeZone.zone.now)]
      end
    end
  end
end
