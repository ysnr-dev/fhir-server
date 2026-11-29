module Fhir
  module FhirPath
    # One element of a JSON resource as seen by FHIRPath.
    #
    #   value - Hash (complex element / resource), a JSON primitive, or nil
    #           for a primitive that exists only through its `_name` sibling
    #   ext   - the `_name` sibling Hash (id / extension) of a primitive
    #   type  - FHIR type name when it is known for certain (taken from a
    #           choice key suffix: `valueQuantity` -> "Quantity"), else nil
    #
    # Values computed by the expression itself (literals, count(), string
    # results, ...) are NOT wrapped: they travel as plain Ruby values.
    Node = Struct.new(:value, :ext, :type) do
      def self.wrap(value)
        case value
        when Node then value
        when Hash
          # Navigation looks up String keys (parsed JSON). A symbol-keyed
          # Hash would make every element look absent -- and absent elements
          # are exactly what many invariants report as violations.
          raise Unsupported, "Expected a Hash with String keys" unless value.each_key.all?(String)

          new(value, nil, nil)
        when String, Numeric, true, false then new(value, nil, nil)
        else raise Unsupported, "Cannot evaluate against a #{value.class}"
        end
      end

      def complex?
        value.is_a?(Hash)
      end

      # The value as a FHIRPath system value. JSON decimals arrive as Float;
      # going through the shortest round-trip string keeps 0.1 as 0.1.
      def scalar
        value.is_a?(Float) ? BigDecimal(value.to_s) : value
      end

      # Child elements named `name`.
      def member(name)
        return primitive_member(name) unless complex?
        # resourceType is JSON syntax, not an element.
        raise Unsupported, "resourceType is not an element" if name == "resourceType"
        return [] if name.start_with?("_")

        hash = value
        return Node.build(hash[name], hash["_#{name}"], nil) if hash.key?(name) || hash.key?("_#{name}")

        choice_members(name)
      end

      # All child elements (arrays expanded), each primitive merged with its
      # `_name` sibling so that it counts once.
      def children
        hash = complex? ? value : ext
        return [] unless hash.is_a?(Hash)

        names = hash.keys.map { |key| key.delete_prefix("_") }.uniq - ["resourceType"]
        names.flat_map { |name| Node.build(hash[name], hash["_#{name}"], nil) }
      end

      def descendants(into = [])
        children.each do |child|
          into << child
          child.descendants(into)
        end
        into
      end

      # A primitive's only children are the id / extension held in `_name`.
      def primitive_member(name)
        case name
        when "id", "extension" then ext.is_a?(Hash) ? Node.build(ext[name], nil, nil) : []
        # FHIR primitives expose their System value as `.value`; it is
        # never needed by R4 invariants and easy to get subtly wrong.
        when "value" then raise Unsupported, "Navigating to the value of a primitive is not supported"
        else []
        end
      end

      # `value` -> valueQuantity / valueString / _valueString ...: only
      # suffixes that are R4 datatype names, never an arbitrary capitalized
      # suffix (`value` must not match `valueSet`).
      def choice_members(name)
        hash = value
        prefix = name
        underscored = "_#{name}"
        return [] unless hash.each_key.any? { |key| key.start_with?(prefix, underscored) }

        Types::CHOICE_SUFFIXES.flat_map do |suffix, type|
          key = "#{name}#{suffix}"
          next [] if Types::NON_CHOICE_KEYS.include?(key)
          next [] unless hash.key?(key) || hash.key?("_#{key}")

          Node.build(hash[key], hash["_#{key}"], type)
        end
      end

      # Nodes for a JSON property value and its `_name` companion. Arrays
      # are expanded; for primitive arrays the two are aligned by index
      # (`"given": ["a", null], "_given": [null, {...}]`).
      def self.build(value, ext, type)
        return [single(value, ext, type)].compact unless value.is_a?(Array) || ext.is_a?(Array)

        values = Array.wrap(value)
        exts = Array.wrap(ext)
        Array.new([values.size, exts.size].max) { |i| single(values[i], exts[i], type) }.compact
      end

      def self.single(value, ext, type)
        raise Unsupported, "Nested arrays are not valid FHIR JSON" if value.is_a?(Array) || ext.is_a?(Array)
        return new(value, nil, type) if value.is_a?(Hash)

        ext = nil unless ext.is_a?(Hash)
        value.nil? && ext.nil? ? nil : new(value, ext, type)
      end
    end
  end
end
