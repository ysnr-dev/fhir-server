module Fhir
  module ExtractionDefinitions
    module Encounter
      # Encounter.class is a bare Coding (not a CodeableConcept), so class_code digs
      # `class.code` directly. Encounter.location/participant are matched by jsonb
      # containment (see SearchDefinitions), so they have no extracted column here.
      # 救急車で搬送されて入院したことを表す fhir-client のローカル拡張(ルート直下
      # extension、valueBoolean)。ambulance 検索で引く。
      AMBULANCE_EXTENSION_URLS = %w[
        http://fhir-client.local/StructureDefinition/encounter-ambulance
      ].freeze

      FIELDS = {
        status: { path: "status" },
        class_code: { path: "class.code" },
        subject_reference: { path: "subject.reference" },
        service_provider_reference: { path: "serviceProvider.reference" },
        period_start: { path: "period.start", transform: :datetime },
        period_end: { path: "period.end", transform: :datetime },
        ambulance: { path: "extension", transform: :extension_boolean, with: AMBULANCE_EXTENSION_URLS }
      }.freeze

      # `class` is a bare Coding (dig the Coding itself, not class.code) so its system
      # is captured alongside the code.
      TOKENS = {
        "status" => { path: "status", kind: :code },
        "class"  => { path: "class", kind: :coding },
        "admit-source" => { path: "hospitalization.admitSource", kind: :codeable_concept }
      }.freeze
    end
  end
end
