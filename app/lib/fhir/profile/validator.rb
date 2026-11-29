require "set"

module Fhir
  module Profile
    # Walks a resource payload against a vendored StructureDefinition snapshot
    # (via ElementTree) and reports conformance issues in the same
    # { code:, diagnostics:, expression: } shape the hand-written per-resource
    # validators use, so Fhir::OperationOutcome.build needs no changes.
    #
    # Checks performed: cardinality (min/max), array-vs-singleton shape,
    # unknown elements, primitive format, fixed[x]/pattern[x], required
    # bindings resolvable from vendored ValueSets/CodeSystems, slicing with
    # `value` discriminators on system/url and `profile` discriminators on the
    # item itself, one level of recursion into vendored datatype/extension
    # profiles referenced via `type[].profile`, the resource TYPE a literal
    # reference points at (targetProfile), and FHIRPath invariants
    # (Fhir::FhirPath -- an expression it cannot evaluate is skipped, never
    # reported). Whether a referenced resource EXISTS stays with the hand
    # validators.
    #
    # Issues are errors (ValidationResult#errors), except invariants the
    # definition itself grades as warnings -- Fhir::Profile.mode decides at the
    # call site (Fhir::Operation) whether errors block a write or only surface
    # via $validate / logs.
    class Validator
      include IssueCollector

      # Invariants the hand validators implement themselves (QuestionnaireValidator
      # / QuestionnaireResponseValidator), following what the JASPEHR IG means
      # rather than its FHIRPath text -- some of those expressions do not say
      # what their description says (jsp-6 compares `type` to an unquoted
      # `choice`). Evaluating them here as well would report the same rule
      # twice, or disagree with it.
      HAND_VALIDATED_INVARIANTS = /\A(jsp-\d+|jsr-\d+|valid-value-institutionNumberExtension)\z/.freeze

      # A literal reference: relative ("Patient/1", optionally versioned) or
      # absolute (".../Patient/1"). Contained ("#x"), urn:uuid and
      # identifier-only references carry no type to check.
      REFERENCE_TYPE_PATTERN = %r{(?:\A|/)([A-Z][A-Za-z]+)/[A-Za-z0-9\-.]{1,64}(?:/_history/[A-Za-z0-9\-.]{1,64})?\z}.freeze

      def self.call(payload, profile_url:)
        new(payload, profile_url).call
      end

      def initialize(payload, profile_url)
        @payload = payload
        @profile_url = profile_url
        @visited_profiles = Set.new
        @reported_invariants = Set.new
        # %resource for invariants: the resource the current element belongs
        # to, which is a contained resource while one is being walked.
        @current_resource = payload
      end

      def call
        definition = DefinitionStore.structure_definition(@profile_url)
        tree = definition && ElementTree.build(definition)
        validate_value(tree, @payload, tree.path) if tree

        validation_result
      end

      private

      # --- single-value dispatch --------------------------------------------

      def validate_value(node, value, expression)
        type_code = single_type_code(node)

        check_fixed_pattern(node, value, expression)
        check_binding(node, value, type_code, expression) if type_code
        check_reference_target(node, value, expression) if type_code == "Reference"
        check_invariants(node, value, expression)

        if type_code && Primitives.known?(type_code)
          result = Primitives.valid?(type_code, value)
          if result == false
            add_error(code: "value", diagnostics: "#{expression} is not a valid #{type_code} (profile: #{@profile_url})",
                      expression: expression)
          end
        else
          recurse_into_profile(node, value, expression)
          walk_complex(node, value, expression) if node.children.any?
        end
      end

      def single_type_code(node)
        return nil if node.types.size != 1

        code = node.types.first["code"]
        return nil if code.nil? || code.start_with?("http://") # FHIRPath pseudo-types (element .id) -- unchecked

        code
      end

      # --- complex object walking -------------------------------------------

      def walk_complex(node, value, expression)
        unless value.is_a?(Hash)
          add_error(code: "structure", diagnostics: "#{expression} must be an object (profile: #{@profile_url})",
                    expression: expression)
          return
        end

        check_unknown_keys(node, value, expression)
        node.children.each_value { |child| validate_child(value, child, expression) }
      end

      def check_unknown_keys(node, value, expression)
        allowed = Set.new(["resourceType"])
        node.children.each_value do |child|
          expand_child_name(child).each do |key|
            allowed << key
            allowed << "_#{key}"
          end
        end

        value.each_key do |key|
          next if allowed.include?(key)

          add_error(code: "structure",
                    diagnostics: "Unknown element '#{key}' is not part of #{node.path} (profile: #{@profile_url})",
                    expression: "#{expression}.#{key}")
        end
      end

      def expand_child_name(child)
        return [child.name] unless child.name.end_with?("[x]")

        expand_choice_keys(child)
      end

      def expand_choice_keys(child)
        base = child.name.delete_suffix("[x]")
        child.types.filter_map do |type|
          suffix = capitalized_type(type["code"])
          suffix && base + suffix
        end
      end

      def capitalized_type(code)
        return nil if code.nil? || code.empty? || code.start_with?("http://")

        code[0].upcase + code[1..]
      end

      # --- one child element (may repeat / be sliced) ------------------------

      def validate_child(value, child, expression_base)
        is_array = child.base_max == "*"
        key, raw = resolve_raw(child, value, expression_base)

        if !raw.nil? && is_array != raw.is_a?(Array)
          add_error(
            code: "structure",
            diagnostics: "#{expression_base}.#{key} must #{is_array ? '' : 'not '}be represented as a JSON array " \
                         "(profile: #{@profile_url})",
            expression: "#{expression_base}.#{key}"
          )
          return
        end

        occurrences = raw.nil? ? [] : (is_array ? raw : [raw])
        check_cardinality(child, occurrences.size, expression_base, key)
        return if occurrences.empty?

        if child.slicing && child.slices.any?
          validate_sliced_occurrences(child, occurrences, expression_base, key, is_array)
        else
          occurrences.each_with_index do |item, index|
            validate_value(child, item, occurrence_expression(expression_base, key, index, is_array))
          end
        end
      end

      def occurrence_expression(expression_base, key, index, is_array)
        is_array ? "#{expression_base}.#{key}[#{index}]" : "#{expression_base}.#{key}"
      end

      def resolve_raw(child, value, expression_base)
        return [child.name, value[child.name]] unless child.name.end_with?("[x]")

        keys = expand_choice_keys(child)
        present = keys.select { |k| value.key?(k) }
        if present.size > 1
          add_error(code: "invariant", diagnostics: "#{expression_base}.#{child.name}: only one of " \
                                                      "#{present.join(', ')} may be present",
                    expression: present.map { |k| "#{expression_base}.#{k}" })
        end

        key = present.first
        [key || child.name.delete_suffix("[x]"), key ? value[key] : nil]
      end

      def check_cardinality(child, count, expression_base, key)
        min = child.min.to_i
        if count < min
          add_error(
            code: "required",
            diagnostics: "#{expression_base}.#{key} is required (profile: #{child.min}..#{child.max || '*'})",
            expression: "#{expression_base}.#{key}"
          )
        end

        return if child.max.nil? || child.max == "*"

        max = child.max.to_i
        return unless count > max

        add_error(
          code: "structure",
          diagnostics: "#{expression_base}.#{key} allows at most #{child.max} occurrence(s) (profile constraint)",
          expression: "#{expression_base}.#{key}"
        )
      end

      # --- slicing -------------------------------------------------------------

      def validate_sliced_occurrences(child, occurrences, expression_base, key, is_array)
        slice_counts = Hash.new(0)

        occurrences.each_with_index do |item, index|
          expr = occurrence_expression(expression_base, key, index, is_array)
          matched = child.slices.find { |slice| slice_matches?(slice, item) }

          if matched
            slice_counts[matched] += 1
            validate_value(matched, item, expr)
            validate_slice_profile(matched, item, expr)
          else
            if child.slicing["rules"] == "closed"
              add_error(
                code: "structure",
                diagnostics: "#{expr} does not match any defined slice of #{child.path} (closed slicing)",
                expression: expr
              )
            end
            validate_value(child, item, expr)
          end
        end

        check_slice_cardinalities(child, slice_counts, expression_base, key)
      end

      def slice_matches?(slice, item)
        return false unless slice.discriminator
        return false unless item.is_a?(Hash)

        # A discriminator path may cross a repeating element (e.g. JP_Observation_Common
        # slices Observation.category by "coding.system", and .coding is itself an
        # array) -- per FHIR slicing rules that's satisfied if ANY value the path
        # resolves to (fanning out over every array encountered along the way)
        # equals the expected value, not just the first one found.
        slice.discriminator.all? do |d|
          d[:profile] ? instance_of_profile?(item, d[:profile]) : dig_values(item, d[:path]).include?(d[:value])
        end
      end

      # A `profile` discriminator asks whether the item conforms to the slice's
      # profile. For a resource (a contained one) the bucket is decided by its
      # type alone and conformance is then REPORTED against that profile
      # (#validate_slice_profile): a malformed contained Encounter is still the
      # encounter slice, and "does not match any slice" would hide what is
      # actually wrong with it. A datatype has no type marker, so there it has
      # to be full conformance.
      def instance_of_profile?(item, profile_url)
        definition = DefinitionStore.structure_definition(profile_url)
        return false unless definition
        return item["resourceType"] == definition["type"] if item.key?("resourceType")

        Validator.call(item, profile_url: profile_url).valid?
      end

      # Only for a profile the slice's own type does not name (the
      # ElementTree::SLICE_PROFILES case): one it does name was already walked
      # by #recurse_into_profile as part of validating the item.
      def validate_slice_profile(slice, item, expression)
        own = slice.types.flat_map { |type| Array(type["profile"]) }.map { |url| url.split("|").first }
        slice.discriminator.each do |d|
          validate_against_profile(d[:profile], item, expression) if d[:profile] && !own.include?(d[:profile])
        end
      end

      def dig_values(value, path)
        collect_values(value, path.to_s.split("."))
      end

      def collect_values(value, segments)
        return [value] if segments.empty?

        segment, *rest = segments
        case value
        when Hash
          collect_values(value[segment], rest)
        when Array
          value.flat_map { |item| collect_values(item, segments) }
        else
          []
        end
      end

      def check_slice_cardinalities(child, slice_counts, expression_base, key)
        child.slices.each do |slice|
          next unless slice.discriminator # unmatchable slice -- can't know how many items belong to it

          count = slice_counts[slice]
          min = slice.min.to_i
          if count < min
            add_error(
              code: "required",
              diagnostics: "#{expression_base}.#{key}:#{slice.slice_name} requires at least " \
                           "#{slice.min} occurrence(s) (profile constraint)",
              expression: "#{expression_base}.#{key}"
            )
          end

          next if slice.max.nil? || slice.max == "*"

          max = slice.max.to_i
          next unless count > max

          add_error(
            code: "structure",
            diagnostics: "#{expression_base}.#{key}:#{slice.slice_name} allows at most " \
                         "#{slice.max} occurrence(s) (profile constraint)",
            expression: "#{expression_base}.#{key}"
          )
        end
      end

      # --- fixed / pattern / binding -------------------------------------------

      def check_fixed_pattern(node, value, expression)
        if node.fixed
          unless PatternMatcher.fixed_match?(node.fixed[:value], value)
            add_error(
              code: "value",
              diagnostics: "#{expression} must be fixed to #{node.fixed[:value].inspect} (profile: #{@profile_url})",
              expression: expression
            )
          end
        elsif node.pattern
          unless PatternMatcher.pattern_match?(node.pattern[:value], value)
            add_error(
              code: "value",
              diagnostics: "#{expression} does not match the required pattern (profile: #{@profile_url})",
              expression: expression
            )
          end
        end
      end

      def check_binding(node, value, type_code, expression)
        binding = node.binding
        return unless binding && binding["strength"] == "required" && binding["valueSet"]

        codes = extract_codes(type_code, value)
        return if codes.nil? || codes.empty?

        expansion = DefinitionStore.expansion(binding["valueSet"])
        return if expansion.nil?
        return if codes.any? { |c| expansion.include?(c) }

        add_error(
          code: "value",
          diagnostics: "#{expression}: code(s) #{codes.join(', ')} not in required binding " \
                       "#{binding['valueSet']} (profile constraint)",
          expression: expression
        )
      end

      def extract_codes(type_code, value)
        case type_code
        when "code"
          value.is_a?(String) ? [value] : nil
        when "Coding"
          return nil unless value.is_a?(Hash)

          value["code"] ? [value["code"]] : []
        when "CodeableConcept"
          return nil unless value.is_a?(Hash)

          Array(value["coding"]).filter_map { |c| c["code"] if c.is_a?(Hash) }
        when "Quantity"
          return nil unless value.is_a?(Hash)

          value["code"] ? [value["code"]] : []
        end
      end

      # --- nested datatype / extension profiles --------------------------------

      # Any vendored profile is recursed into; anything else (HL7 base types,
      # canonicals from IG dependencies we don't ship) falls out below when
      # DefinitionStore has no definition for it.
      def recurse_into_profile(node, value, expression)
        return unless node.types.size == 1

        validate_against_profile(node.types.first["profile"]&.first&.split("|")&.first, value, expression)
      end

      def validate_against_profile(profile_url, value, expression)
        return if profile_url.blank?
        return if @visited_profiles.include?(profile_url)

        definition = DefinitionStore.structure_definition(profile_url)
        return unless definition

        tree = ElementTree.build(definition)
        return unless tree

        @visited_profiles << profile_url
        within_resource(value) { validate_value(tree, value, expression) }
        @visited_profiles.delete(profile_url)
      end

      def within_resource(value)
        previous = @current_resource
        @current_resource = value if value.is_a?(Hash) && value.key?("resourceType")
        yield
      ensure
        @current_resource = previous
      end

      # --- reference targets ---------------------------------------------------

      # Only the TYPE named by a literal reference is checked, against the
      # resource types the element's targetProfile allows (reduced to type
      # names at vendor time; absent when they could not all be resolved).
      def check_reference_target(node, value, expression)
        allowed = node.types.first["targetTypes"]
        return if allowed.blank? || !value.is_a?(Hash)

        reference = value["reference"]
        type = reference.is_a?(String) && reference[REFERENCE_TYPE_PATTERN, 1]
        return if type.blank? || allowed.include?(type)

        add_error(
          code: "value",
          diagnostics: "#{expression}.reference points to #{type}, but only #{allowed.join(', ')} " \
                       "may be referenced here (profile: #{@profile_url})",
          expression: "#{expression}.reference"
        )
      end

      # --- FHIRPath invariants -------------------------------------------------

      # false is the only reportable outcome: nil means Fhir::FhirPath could not
      # evaluate the expression, and an unevaluated rule is not a broken one.
      # The same value is walked once per profile layered on it (an extension's
      # element, then the extension's own profile), each repeating the base
      # invariants, so a rule is reported once per place.
      def check_invariants(node, value, expression)
        return unless value.is_a?(Hash)

        node.constraints.each do |constraint|
          key = constraint["key"]
          next if key.match?(HAND_VALIDATED_INVARIANTS)
          next unless FhirPath.check(constraint["expression"], value,
                                     resource: @current_resource, root_resource: @payload) == false
          next unless @reported_invariants.add?([key, expression])

          issue = { code: "invariant", diagnostics: "#{expression}: #{constraint['human']} (#{key}: #{constraint['expression']})",
                    expression: expression }
          constraint["severity"] == "warning" ? add_warning(**issue) : add_error(**issue)
        end
      end
    end
  end
end
