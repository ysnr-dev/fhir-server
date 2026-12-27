module Fhir
  # Checks that a resource is shaped the way FHIR R4 JSON is: repeating elements
  # are arrays, datatypes and backbone elements are objects, primitives have
  # their JSON type. This is what the code behind it -- the hand validators, the
  # search-column extraction, everything that reads stored content -- takes for
  # granted, so it runs before any of them and always blocks a write, whatever
  # Fhir::Profile.mode says.
  #
  # Cardinality, formats, bindings and elements FHIR does not define are not
  # shape, and stay with the validators and Fhir::Profile. A null element is
  # treated as absent.
  #
  # The table is vendored by `bin/rails fhir_r4:vendor_structure` (its layout is
  # described in lib/tasks/fhir_r4.rake) and only read here.
  class Structure
    include IssueCollector

    PATH = Rails.root.join("vendor", "fhir_r4", "structure.json")

    PRIMITIVES = {
      "string" => [->(value) { value.is_a?(String) }, "a string"],
      "boolean" => [->(value) { value == true || value == false }, "a boolean"],
      "integer" => [->(value) { value.is_a?(Integer) }, "an integer"],
      "decimal" => [->(value) { value.is_a?(Numeric) }, "a number"]
    }.freeze

    # The half of a primitive that carries its id and extensions ("_birthDate").
    PRIMITIVE_EXTENSION = { "id" => "string", "extension" => "Extension[]" }.freeze

    def self.call(resource)
      new(resource).call
    end

    def self.table
      @table ||= JSON.parse(File.read(PATH)).fetch("types").freeze
    end

    def initialize(resource)
      @resource = resource
    end

    def call
      check_resource(@resource, @resource["resourceType"])
      check_text(@resource, @resource["resourceType"])
      validation_result
    end

    private

    # A contained resource of a type this server does not serve has no table
    # entry; all that is asked of it is to be a resource.
    def check_resource(resource, path)
      return add_shape_error(path, "a resource object") unless resource.is_a?(Hash)

      type = resource["resourceType"]
      return add_shape_error("#{path}.resourceType", "the name of a resource type") unless type.is_a?(String)

      elements = self.class.table[type]
      check_elements(resource, elements, path) if elements
    end

    def check_elements(object, elements, path)
      object.each do |key, value|
        next if value.nil?

        if (shape = elements[key])
          check_element(value, shape, "#{path}.#{key}")
        elsif key.start_with?("_") && primitive?(elements[key.delete_prefix("_")])
          check_primitive_extension(value, elements[key.delete_prefix("_")], "#{path}.#{key}")
        end
      end
    end

    def check_element(value, shape, path)
      type = shape.delete_suffix("[]")
      return check_value(value, type, path) unless shape.end_with?("[]")
      return add_shape_error(path, "an array") unless value.is_a?(Array)

      value.each_with_index do |item, index|
        # null holds the place of a repeated primitive that has only extensions.
        next if item.nil? && PRIMITIVES.key?(type)

        check_value(item, type, "#{path}[#{index}]")
      end
    end

    def check_value(value, type, path)
      if (matches, expected = PRIMITIVES[type])
        add_error(code: "value", diagnostics: "#{path} must be #{expected}", expression: path) unless matches.call(value)
      elsif type == "Resource"
        check_resource(value, path)
      elsif value.is_a?(Hash)
        check_elements(value, self.class.table.fetch(type), path)
      else
        add_shape_error(path, "#{type.include?('.') ? 'an' : "a #{type}"} object")
      end
    end

    def check_primitive_extension(value, shape, path)
      items = shape.end_with?("[]") ? value : [value]
      return add_shape_error(path, "an array") unless items.is_a?(Array)

      items.compact.each do |item|
        item.is_a?(Hash) ? check_elements(item, PRIMITIVE_EXTENSION, path) : add_shape_error(path, "an object")
      end
    end

    def primitive?(shape)
      shape && PRIMITIVES.key?(shape.delete_suffix("[]"))
    end

    # Text PostgreSQL cannot store, wherever it is: FHIR strings may not contain
    # U+0000, and half a surrogate pair ("\ud800") is not Unicode text.
    def check_text(node, path)
      case node
      when Hash
        node.each do |key, value|
          storable?(key) ? check_text(value, "#{path}.#{key}") : add_text_error(path)
        end
      when Array then node.each_with_index { |item, index| check_text(item, "#{path}[#{index}]") }
      when String then add_text_error(path) unless storable?(node)
      end
    end

    def storable?(text)
      text.valid_encoding? && !text.include?("\u0000")
    end

    def add_text_error(path)
      add_error(code: "value", diagnostics: "#{path} contains characters that are not valid text", expression: path)
    end

    def add_shape_error(path, expected)
      add_error(code: "structure", diagnostics: "#{path} must be #{expected}", expression: path)
    end
  end
end
