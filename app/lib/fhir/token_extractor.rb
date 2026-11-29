module Fhir
  # Turns a resource's declarative token map (Fhir::ExtractionDefinitions::*::TOKENS,
  # keyed by canonical search-param name) into the (system, code) rows that populate
  # resource_tokens. Unlike Fhir::FieldExtractor -- which flattens each element to a
  # single search column -- this emits EVERY coding of a CodeableConcept, so a resource
  # coded in both LOINC and a local system is findable by either.
  #
  # `kind` classifies the shape at `path`:
  #   :code                    primitive code           -> [(nil, code)]
  #   :code_list               0..* primitive codes     -> one row per entry
  #   :codeable_concept        0..1 CodeableConcept      -> one row per coding
  #   :codeable_concept_list   0..* CodeableConcept      -> one row per coding, all concepts
  #   :coding                  0..1 bare Coding          -> [(system, code)]
  #   :coding_list             0..* bare Coding          -> one row per coding
  #   :coding_list_nested      0..* of (1..* bare Coding) -> one row per coding, all lists
  #   :identifier              0..1 Identifier           -> [(identifier.system, identifier.value)]
  module TokenExtractor
    # Tokens every resource type has, on top of its own TOKENS map: the search
    # params Fhir::Search::SYSTEM_PARAMS resolves through resource_tokens.
    # meta.tag is the only client-owned meta child that is stored (see
    # Fhir::Repository), so it is the only one searchable.
    SYSTEM_TOKENS = {
      "_tag" => { path: "meta.tag", kind: :coding_list }
    }.freeze

    module_function

    # Returns [{ param_name:, system:, code: }, ...]; rows with a blank code are dropped
    # and a blank system is normalized to nil (so `|code` can match "no system").
    def rows(content, tokens_spec)
      resource = content || {}

      tokens_spec.flat_map do |param_name, specs|
        # A param may read several elements (combo-code: Observation.code and
        # every component.code), given as an array of specs.
        found = Array.wrap(specs).flat_map { |spec| pairs(dig_path(resource, spec[:path]), spec[:kind]) }
        found.uniq.filter_map do |system, code|
          next if code.blank?

          { param_name: param_name.to_s, system: system.presence, code: code }
        end
      end
    end

    # Unlike Fhir::FieldExtractor#dig_path this one steps through arrays: a key
    # applied to an Array collects that key from every element. It is what lets a
    # code buried in a repeating backbone element be searched as a token without a
    # bespoke kind -- "participant.status" on Appointment yields every
    # participant's status, which :code_list then turns into one row each.
    def dig_path(resource, path)
      path.to_s.split(".").reduce(resource) do |node, key|
        case node
        when Hash then node[key]
        when Array then node.filter_map { |element| element[key] if element.is_a?(Hash) }
        end
      end
    end

    # Returns an array of [system, code] pairs for the node at `path`, per `kind`.
    def pairs(node, kind)
      case kind
      when :code                  then node.is_a?(String) ? [[nil, node]] : []
      when :code_list             then Array(node).select { |c| c.is_a?(String) }.map { |c| [nil, c] }
      when :codeable_concept      then concept_codings(node)
      when :codeable_concept_list then Array(node).flat_map { |cc| concept_codings(cc) }
      when :coding                then coding_pair(node)
      when :coding_list           then Array(node).flat_map { |c| coding_pair(c) }
      # dig_path が配列を 1 段しか踏み越えないので、配列の中の Coding 配列
      # (Provenance.signature[].type)はここでもう 1 段ほどく。
      when :coding_list_nested    then Array(node).flat_map { |list| Array(list).flat_map { |c| coding_pair(c) } }
      when :identifier            then node.is_a?(Hash) ? [[node["system"], node["value"]]] : []
      else []
      end
    end

    def concept_codings(concept)
      return [] unless concept.is_a?(Hash)

      Array(concept["coding"]).flat_map { |c| coding_pair(c) }
    end

    def coding_pair(coding)
      coding.is_a?(Hash) ? [[coding["system"], coding["code"]]] : []
    end
  end
end
