require "bigdecimal"

module Fhir
  module FhirPath
    # Precedence-climbing parser producing a frozen Array-based AST:
    #
    #   [:lit, value]  [:empty]  [:this]  [:index]  [:env, name]
    #   [:ident, name]                    first step of a path (may be a type name)
    #   [:member, target, name]           target.name
    #   [:call, target|nil, :fn_x, args]  target.x(args) / x(args)
    #   [:at, target, index_expr]         target[index]
    #   [:neg, expr]
    #   [:bin, op, left, right]
    #   [:type, "is"|"as", expr, type_name]
    #
    # Unknown functions and literals are rejected HERE rather than at
    # evaluation time so that an expression is either always evaluable or
    # never: a validator must not accept/reject depending on which branch a
    # particular resource happens to reach.
    class Parser
      # Binary operators by FHIRPath precedence (higher binds tighter). All
      # are left-associative.
      PRECEDENCE = {
        "implies" => 1,
        "or" => 2, "xor" => 2,
        "and" => 3,
        "in" => 4, "contains" => 4,
        "=" => 5, "~" => 5, "!=" => 5, "!~" => 5,
        "<" => 6, "<=" => 6, ">" => 6, ">=" => 6,
        "|" => 7,
        "is" => 8, "as" => 8,
        "+" => 9, "-" => 9, "&" => 9,
        "*" => 10, "/" => 10, "div" => 10, "mod" => 10
      }.freeze
      KEYWORD_OPERATORS = %w[implies or xor and in contains is as div mod].freeze

      # Supported functions and their accepted argument counts.
      FUNCTIONS = {
        "empty" => 0..0, "exists" => 0..1, "all" => 1..1, "allTrue" => 0..0, "anyTrue" => 0..0,
        "allFalse" => 0..0, "anyFalse" => 0..0, "not" => 0..0, "count" => 0..0, "distinct" => 0..0,
        "isDistinct" => 0..0, "where" => 1..1, "select" => 1..1, "repeat" => 1..1, "first" => 0..0,
        "last" => 0..0, "tail" => 0..0, "skip" => 1..1, "take" => 1..1, "single" => 0..0,
        "union" => 1..1, "combine" => 1..1, "intersect" => 1..1, "exclude" => 1..1,
        "subsetOf" => 1..1, "supersetOf" => 1..1, "iif" => 2..3, "hasValue" => 0..0,
        "children" => 0..0, "descendants" => 0..0, "ofType" => 1..1, "is" => 1..1, "as" => 1..1,
        "toString" => 0..0, "toInteger" => 0..0, "toDecimal" => 0..0, "length" => 0..0,
        "startsWith" => 1..1, "endsWith" => 1..1, "contains" => 1..1, "matches" => 1..1,
        "replaceMatches" => 2..2, "replace" => 2..2, "substring" => 1..2, "indexOf" => 1..1,
        "upper" => 0..0, "lower" => 0..0, "trim" => 0..0, "extension" => 1..1, "trace" => 1..2,
        "today" => 0..0, "now" => 0..0
      }.freeze
      TYPE_FUNCTIONS = %w[ofType is as].freeze
      # `4 days`, `1 'cm'`: quantity literals, which need UCUM to compare.
      CALENDAR_UNITS = %w[
        year years month months week weeks day days hour hours
        minute minutes second seconds millisecond milliseconds
      ].freeze

      def self.parse(source)
        new(Lexer.tokenize(source)).parse
      end

      def initialize(tokens)
        @tokens = tokens
        @position = 0
      end

      def parse
        ast = expression(1)
        raise ParseError, "Unexpected #{describe(peek)} at #{peek.pos}" unless peek.type == :eof

        deep_freeze(ast)
      end

      private

      def expression(min_precedence)
        left = unary
        loop do
          operator = binary_operator(peek)
          precedence = operator && PRECEDENCE[operator]
          break if precedence.nil? || precedence < min_precedence

          advance
          left =
            if %w[is as].include?(operator)
              [:type, operator, left, type_specifier]
            else
              [:bin, operator, left, expression(precedence + 1)]
            end
        end
        left
      end

      def binary_operator(token)
        case token.type
        when :symbol then token.value if PRECEDENCE.key?(token.value)
        when :ident then token.value if KEYWORD_OPERATORS.include?(token.value)
        end
      end

      # Polarity binds tighter than any binary operator but looser than
      # invocation: `-a.b * c` is `(-(a.b)) * c`.
      def unary
        if symbol?("-")
          advance
          [:neg, unary]
        elsif symbol?("+")
          advance
          unary
        else
          postfix(primary)
        end
      end

      def postfix(node)
        loop do
          if symbol?(".")
            advance
            node = invocation(node)
          elsif symbol?("[")
            advance
            index = expression(1)
            expect_symbol("]")
            node = [:at, node, index]
          else
            return node
          end
        end
      end

      # After a dot any identifier -- keyword or not -- is a member or
      # function name.
      def invocation(target)
        token = advance
        unless %i[ident delimited].include?(token.type)
          raise ParseError, "Expected a name after '.' at #{token.pos}, got #{describe(token)}"
        end
        return function_call(target, token.value) if token.type == :ident && symbol?("(")

        [:member, target, token.value]
      end

      def primary
        token = advance
        case token.type
        when :string then [:lit, token.value.freeze]
        when :number then number(token)
        when :datetime then [:lit, Temporal.literal(token.value, :date_time)]
        when :time then [:lit, Temporal.literal(token.value, :time)]
        when :env then [:env, token.value]
        when :special then special(token)
        when :delimited then [:ident, token.value]
        when :ident then identifier(token)
        when :symbol then symbol_primary(token)
        else raise ParseError, "Unexpected #{describe(token)} at #{token.pos}"
        end
      end

      def symbol_primary(token)
        case token.value
        when "("
          inner = expression(1)
          expect_symbol(")")
          inner
        when "{"
          expect_symbol("}")
          [:empty]
        else
          raise ParseError, "Unexpected #{describe(token)} at #{token.pos}"
        end
      end

      def identifier(token)
        return function_call(nil, token.value) if symbol?("(")
        return [:lit, token.value == "true"] if %w[true false].include?(token.value)

        [:ident, token.value]
      end

      def special(token)
        case token.value
        when "this" then [:this]
        when "index" then [:index]
        else raise Unsupported, "$#{token.value} is not supported"
        end
      end

      def number(token)
        following = peek
        if following.type == :string || (following.type == :ident && CALENDAR_UNITS.include?(following.value))
          raise Unsupported, "Quantity literals are not supported"
        end

        [:lit, token.value.include?(".") ? BigDecimal(token.value) : token.value.to_i]
      end

      def function_call(target, name)
        expect_symbol("(")
        arguments = []
        unless symbol?(")")
          loop do
            arguments << expression(1)
            break unless symbol?(",")

            advance
          end
        end
        expect_symbol(")")

        arity = FUNCTIONS[name]
        raise Unsupported, "Function #{name}() is not supported" if arity.nil?
        raise ParseError, "Wrong number of arguments for #{name}()" unless arity.cover?(arguments.size)

        arguments = [type_argument(arguments.first, name)] if TYPE_FUNCTIONS.include?(name)
        [:call, target, :"fn_#{name}", arguments]
      end

      # `is Quantity` / `as FHIR.dateTime`: a (possibly qualified) type name.
      def type_specifier
        parts = [type_name_part]
        while symbol?(".") && %i[ident delimited].include?(@tokens[@position + 1].type)
          advance
          parts << type_name_part
        end
        raise ParseError, "Malformed type specifier" if parts.size > 2

        Types.normalize(*([nil] * (2 - parts.size)), *parts)
      end

      def type_name_part
        token = advance
        return token.value if %i[ident delimited].include?(token.type)

        raise ParseError, "Expected a type name at #{token.pos}, got #{describe(token)}"
      end

      # ofType(Quantity) / is(FHIR.Quantity): the argument parses as a path
      # expression but denotes a type name.
      def type_argument(argument, function)
        case argument
        in [:ident, name] then Types.normalize(nil, name)
        in [:member, [:ident, namespace], name] then Types.normalize(namespace, name)
        else raise ParseError, "#{function}() expects a type name"
        end
      end

      def peek
        @tokens[@position]
      end

      def advance
        token = @tokens[@position]
        @position += 1 unless token.type == :eof
        token
      end

      def symbol?(value)
        token = peek
        token.type == :symbol && token.value == value
      end

      def expect_symbol(value)
        token = advance
        return if token.type == :symbol && token.value == value

        raise ParseError, "Expected '#{value}' at #{token.pos}, got #{describe(token)}"
      end

      def describe(token)
        token.type == :eof ? "end of expression" : token.value.inspect
      end

      def deep_freeze(node)
        node.each { |child| deep_freeze(child) if child.is_a?(Array) } if node.is_a?(Array)
        node.freeze
      end
    end
  end
end
