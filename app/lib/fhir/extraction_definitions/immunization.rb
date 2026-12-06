module Fhir
  module ExtractionDefinitions
    module Immunization
      # 次回接種予定日を持つ JP Core の拡張(ルート直下 extension、valueDate)。
      NEXT_DOSE_EXTENSION_URLS = %w[
        http://jpfhir.jp/fhir/core/Extension/StructureDefinition/JP_Immunization_DueDateOfNextDose
      ].freeze

      # occurrence[x] is a choice; only occurrenceDateTime is extracted to the point
      # column. lotNumber is a plain string element.
      FIELDS = {
        status: { path: "status" },
        vaccine_code: { path: "vaccineCode", transform: :coding_code },
        vaccine_text: { path: "vaccineCode", transform: :concept_text },
        patient_reference: { path: "patient.reference" },
        occurrence_time: { path: "occurrenceDateTime", transform: :datetime },
        lot_number: { path: "lotNumber" },
        next_dose_date: { path: "extension", transform: :extension_date, with: NEXT_DOSE_EXTENSION_URLS }
      }.freeze

      TOKENS = {
        "status"       => { path: "status", kind: :code },
        "vaccine-code" => { path: "vaccineCode", kind: :codeable_concept }
      }.freeze
    end
  end
end
