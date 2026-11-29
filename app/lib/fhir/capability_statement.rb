module Fhir
  # Builds the server's CapabilityStatement from Fhir::ResourceRegistry so the
  # advertised resources, profiles, and search parameters stay in sync with what
  # the server actually implements instead of being hand-maintained.
  module CapabilityStatement
    SERVER_INTERACTIONS = %w[transaction batch history-system].freeze
    RESOURCE_INTERACTIONS = %w[read vread update patch delete history-instance history-type search-type create].freeze

    # Maps a search-definition param type (see Fhir::SearchDefinitions) to its
    # FHIR search parameter type code.
    SEARCH_PARAM_TYPES = {
      identifier: "token",
      string: "string",
      token: "token",
      boolean: "token",
      date: "date",
      datetime: "date",
      reference: "reference",
      token_or_text: "token",
      uri: "uri",
      quantity: "quantity",
      composite: "composite"
    }.freeze

    module_function

    def build(date:, base_url: nil)
      rest = {
        "mode" => "server",
        "interaction" => SERVER_INTERACTIONS.map { |code| { "code" => code } },
        "resource" => ResourceRegistry.types.map { |type| resource_component(type) } + [audit_event_component],
        "operation" => [
          { "name" => "export", "definition" => "http://hl7.org/fhir/uv/bulkdata/OperationDefinition/export" }
        ],
        # GET /Patient/{id}/{type} (compartment search).
        "compartment" => ["http://hl7.org/fhir/CompartmentDefinition/patient"]
      }
      rest = { "security" => security_component(base_url) }.merge(rest) if Auth.enabled?

      {
        "resourceType" => "CapabilityStatement",
        "status" => "active",
        "date" => date,
        "kind" => "instance",
        "fhirVersion" => "4.0.1",
        "format" => %w[application/fhir+json json],
        "instantiates" => ["http://hl7.org/fhir/uv/bulkdata/CapabilityStatement/bulk-data"],
        # タイムゾーンを持たない検索値をどのゾーンで解釈するか(Fhir::LocalTimeZone)。
        # クライアントが「日付だけ渡してよいか」を判断できるよう明示する。
        "implementation" => {
          "description" => "Local timezone for timezone-less date search values: #{LocalTimeZone.zone.name} " \
                           "(#{LocalTimeZone.zone.now.formatted_offset})"
        },
        "rest" => [rest]
      }
    end

    # Advertised only while enforcement is on, using the standard SMART
    # oauth-uris extension so clients can discover the token and authorize
    # endpoints from /metadata as well as /.well-known/smart-configuration.
    def security_component(base_url)
      {
        "service" => [
          {
            "coding" => [
              { "system" => "http://terminology.hl7.org/CodeSystem/restful-security-service", "code" => "SMART-on-FHIR" }
            ]
          }
        ],
        "extension" => [
          {
            "url" => "http://fhir-registry.smarthealthit.org/StructureDefinition/oauth-uris",
            "extension" => [
              { "url" => "authorize", "valueUri" => "#{base_url}/oauth/authorize" },
              { "url" => "token", "valueUri" => "#{base_url}/oauth/token" }
            ]
          }
        ]
      }
    end

    def resource_component(resource_type)
      entry = ResourceRegistry.entry_for(resource_type)
      component = {
        "type" => resource_type,
        "profile" => entry.fetch(:profile),
        "interaction" => RESOURCE_INTERACTIONS.map { |code| { "code" => code } },
        "conditionalCreate" => true,
        # Both If-None-Match and If-Modified-Since are honored on read.
        "conditionalRead" => "full-support",
        "conditionalUpdate" => true,
        "conditionalDelete" => "multiple",
        # Chained search (one hop) and _has (one level) are also supported on
        # reference params, but CapabilityStatement has no structural way to
        # advertise chaining -- documented here only.
        "searchInclude" => search_includes(resource_type),
        "searchRevInclude" => search_rev_includes(resource_type),
        "searchParam" => search_params(entry.fetch(:search_params)),
        "operation" => operations(resource_type)
      }
      # The variants a client may claim in meta.profile instead of the default.
      variants = ResourceRegistry.profile_variants(resource_type)
      variants.any? ? component.merge("supportedProfile" => variants) : component
    end

    # The audit trail is outside ResourceRegistry (server-generated, read-only),
    # so its narrower capability set is declared by hand.
    def audit_event_component
      {
        "type" => "AuditEvent",
        "profile" => "http://hl7.org/fhir/StructureDefinition/AuditEvent",
        "interaction" => [{ "code" => "read" }, { "code" => "search-type" }],
        "searchParam" => [
          { "name" => "date", "type" => "date" },
          { "name" => "agent", "type" => "token" },
          { "name" => "subtype", "type" => "token" },
          { "name" => "entity", "type" => "reference" },
          { "name" => "entity-type", "type" => "token" }
        ]
      }
    end

    # $validate is available on every type; $everything only on Patient, and the
    # two compartment-level Bulk Data exports on Patient and Group. The IG names
    # all three export operations "export" and distinguishes them by
    # OperationDefinition; this file names them for their level instead, so the
    # three entries stay distinguishable within one CapabilityStatement.
    def operations(resource_type)
      list = [
        { "name" => "validate", "definition" => "http://hl7.org/fhir/OperationDefinition/Resource-validate" },
        # 独自 operation: date 検索パラメータの値の重複なし集合(Fhir::DistinctDates)。
        { "name" => "distinct-dates", "definition" => "http://fhir-server.local/OperationDefinition/distinct-dates" },
        # 独自 operation: 検索パラメータの値ごとの件数(Fhir::CountBy)。
        { "name" => "count-by", "definition" => "http://fhir-server.local/OperationDefinition/count-by" },
        # 独自 operation: identifier system ごとの次の番号(Fhir::NextIdentifier)。
        { "name" => "next-identifier", "definition" => "http://fhir-server.local/OperationDefinition/next-identifier" }
      ]
      case resource_type
      when "Observation"
        list << { "name" => "lastn", "definition" => "http://hl7.org/fhir/OperationDefinition/Observation-lastn" }
      when "Patient"
        list << { "name" => "everything", "definition" => "http://hl7.org/fhir/OperationDefinition/Patient-everything" }
        list << { "name" => "patient-export", "definition" => "http://hl7.org/fhir/uv/bulkdata/OperationDefinition/patient-export" }
      when "Group"
        list << { "name" => "group-export", "definition" => "http://hl7.org/fhir/uv/bulkdata/OperationDefinition/group-export" }
      end
      list
    end

    # Derived from the _include/_revinclude allow-list so the advertisement
    # stays in sync with what IncludeResolver actually honors. Aliases (e.g.
    # "patient" for "subject") are advertised too, since lookup resolves them.
    def search_includes(resource_type)
      SearchReferences::MAP.fetch(resource_type, {}).keys.map { |param| "#{resource_type}:#{param}" }
    end

    def search_rev_includes(resource_type)
      SearchReferences::MAP.flat_map do |source_type, params|
        params.filter_map do |param, definition|
          "#{source_type}:#{param}" if definition[:targets]&.include?(resource_type)
        end
      end
    end

    # _id, _lastUpdated and _tag are handled implicitly by Fhir::Search for every type
    # (Search::SYSTEM_PARAMS), so they bracket the type-specific params rather than
    # living in the definitions.
    def search_params(definitions)
      declared = definitions.map do |name, definition|
        { "name" => name, "type" => SEARCH_PARAM_TYPES.fetch(definition[:type]) }
      end

      [{ "name" => "_id", "type" => "token" }] + declared +
        [{ "name" => "_lastUpdated", "type" => "date" }, { "name" => "_tag", "type" => "token" }]
    end
  end
end
