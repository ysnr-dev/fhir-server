module Fhir
  module SearchDefinitions
    module Immunization
      # `date` searches occurrence[x]; only occurrenceDateTime is extracted.
      # `next-dose-date` は次回接種予定日(JP Core の拡張)。次回予定を過ぎた患者を患者をまたいで引く。
      PARAMS = {
        "identifier"   => { type: :identifier },
        "status"       => { type: :token, column: :status },
        "vaccine-code" => { type: :token_or_text, text_column: :vaccine_text },
        "patient"      => { type: :reference, column: :patient_reference, target_type: "Patient" },
        "date"         => { type: :datetime, column: :occurrence_time },
        "lot-number"   => { type: :string, column: :lot_number },
        "next-dose-date" => { type: :date, column: :next_dose_date }
      }.freeze
    end
  end
end
