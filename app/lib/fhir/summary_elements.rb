module Fhir
  # `_summary=true`: narrows a resource to the elements the FHIR R4 base
  # definitions mark isSummary. The per-type table is vendored by
  # `bin/rails fhir_r4:vendor_summary` into vendor/fhir_r4/summary_elements.json
  # and only read here -- never fetched at runtime.
  #
  # Table shape (see lib/tasks/fhir_r4.rake):
  #   { "identifier" => true, "deceased[x]" => true, "link" => { "other" => true, "type" => true } }
  # `true` keeps the element whole, a Hash keeps only the listed children of a
  # backbone element (recursively, for each array entry).
  module SummaryElements
    PATH = Rails.root.join("vendor", "fhir_r4", "summary_elements.json")
    # resourceType is not an element (so never in the table) but every resource
    # must carry it.
    ALWAYS = %w[resourceType].freeze

    module_function

    def known_type?(resource_type)
      table.key?(resource_type)
    end

    # Returns the narrowed copy, or nil when the type has no table (the caller
    # then leaves the resource as it is rather than guess).
    def slice(resource)
      tree = table[resource["resourceType"]]
      tree && slice_node(resource, tree).merge(resource.slice(*ALWAYS))
    end

    def slice_node(node, tree)
      node.each_with_object({}) do |(key, value), kept|
        rule = rule_for(tree, key)
        next unless rule

        kept[key] = rule == true ? value : slice_children(value, rule)
      end
    end
    private_class_method :slice_node

    def slice_children(value, tree)
      case value
      when Array then value.map { |entry| entry.is_a?(Hash) ? slice_node(entry, tree) : entry }
      when Hash then slice_node(value, tree)
      else value
      end
    end
    private_class_method :slice_children

    # A JSON key matches its element by name, as a choice type
    # ("deceasedBoolean" for "deceased[x]"), or as the primitive-extension
    # sibling of either ("_birthDate").
    def rule_for(tree, key)
      name = key.delete_prefix("_")
      return tree[name] if tree.key?(name)

      tree.each do |element, rule|
        next unless element.end_with?("[x]")

        stem = element.delete_suffix("[x]")
        return rule if name.start_with?(stem) && name[stem.length]&.match?(/[A-Z]/)
      end
      nil
    end
    private_class_method :rule_for

    def table
      @table ||= JSON.parse(File.read(PATH)).fetch("types").freeze
    end
    private_class_method :table
  end
end
