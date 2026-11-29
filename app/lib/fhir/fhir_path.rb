require "concurrent/map"

module Fhir
  # A FHIRPath (N1) subset evaluator for StructureDefinition invariants
  # (`constraint.expression`), run against resources parsed from JSON into
  # plain Hash/Array structures -- i.e. WITHOUT type information.
  #
  # The result feeds a decision to reject writes with 422, so the governing
  # rule is "never guess": anything this evaluator cannot decide with
  # certainty (unknown function, a type test JSON alone cannot answer,
  # an ambiguous date comparison, ...) raises Unsupported, which `check`
  # reports as nil ("could not evaluate") rather than as a violation.
  #
  # Pieces: Lexer -> Parser (AST, memoized per expression string) ->
  # Evaluator, with Node (JSON navigation incl. choice types and `_name`
  # primitive extensions), Types (is/as/ofType), Temporal (partial dates)
  # and Regex (Java-flavoured regex -> Ruby) as helpers.
  module FhirPath
    # The expression cannot be evaluated: unsupported syntax/function, or a
    # runtime situation where the answer is not certain.
    class Unsupported < StandardError; end
    # The expression is not syntactically valid FHIRPath (as far as this
    # subset knows). A subclass so callers only ever need to rescue one thing.
    class ParseError < Unsupported; end

    # Expressions come from vendored StructureDefinitions, so the set is
    # bounded in practice; the cap only stops a caller that feeds generated
    # expression strings from growing the cache without limit.
    CACHE_LIMIT = 5_000
    CACHE = Concurrent::Map.new
    private_constant :CACHE

    module_function

    # Returns the result collection as an Array of plain Ruby values
    # (Hash / String / Integer / Float / BigDecimal / true / false; date
    # literals come back as their string form). Raises Unsupported when the
    # expression cannot be evaluated.
    #
    # node          - the evaluation context: a Hash (resource or element), a
    #                 bare primitive, or FhirPath.primitive(...) for a
    #                 primitive that carries a `_name` sibling.
    # resource      - %resource (defaults to node)
    # root_resource - %rootResource (defaults to resource)
    def evaluate(expression, node, resource: nil, root_resource: nil)
      ast = parse(expression)
      context = Node.wrap(node)
      resource_node = resource.nil? ? context : Node.wrap(resource)
      root_node = root_resource.nil? ? resource_node : Node.wrap(root_resource)

      Evaluator.new(context, resource_node, root_node).run(ast).map { |item| unwrap(item) }
    rescue Regexp::TimeoutError
      raise Unsupported, "Regular expression timed out"
    rescue SystemStackError
      raise Unsupported, "Expression or resource is nested too deeply"
    end

    # Invariant check: true = satisfied, false = violated, nil = could not be
    # evaluated. An empty result counts as satisfied (FHIRPath convention for
    # invariants). Never raises: this sits on the write path, and a bug here
    # must degrade to "not checked", not to a 500.
    def check(expression, node, resource: nil, root_resource: nil)
      result = evaluate(expression, node, resource: resource, root_resource: root_resource)
      return true if result.empty?
      return nil unless result.size == 1

      value = result.first
      [true, false].include?(value) ? value : nil
    rescue StandardError, SystemStackError
      nil
    end

    # Builds a context node for a primitive element so that its `_name`
    # sibling (id / extension) and, when the caller knows it from the
    # ElementDefinition, its FHIR type are visible to the expression. A Hash
    # context cannot express either. `value` may be nil for a primitive that
    # only has extensions.
    def primitive(value, extension = nil, type: nil)
      Node.new(value, extension.is_a?(Hash) ? extension : nil, type)
    end

    # Parsed AST for the expression, memoized per expression string. A parse
    # failure is memoized too, so an unsupported invariant costs one parse.
    def parse(expression)
      raise ParseError, "Expression must be a String" unless expression.is_a?(String)

      cached = CACHE[expression]
      if cached.nil?
        cached = begin
          Parser.parse(expression)
        rescue Unsupported => e
          e
        rescue SystemStackError
          ParseError.new("Expression is nested too deeply")
        end
        CACHE[expression.dup.freeze] = cached if CACHE.size < CACHE_LIMIT
      end
      # Re-raise a fresh exception: a shared exception object would have its
      # backtrace rewritten by concurrent threads.
      raise cached.class, cached.message if cached.is_a?(Unsupported)

      cached
    end

    def unwrap(item)
      case item
      when Node then item.value
      when Temporal then item.to_s
      else item
      end
    end
    private_class_method :unwrap
  end
end
