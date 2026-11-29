module Fhir
  module SearchDefinitions
    module Encounter
      PARAMS = {
        "identifier" => { type: :identifier },
        "status"     => { type: :token, column: :status },
        "class"      => { type: :token, column: :class_code },
        "subject"          => { type: :reference, column: :subject_reference,
                                 target_type: "Patient", aliases: %w[patient] },
        "service-provider" => { type: :reference, column: :service_provider_reference, target_type: "Organization" },
        # Encounter.location[].location and Encounter.participant[].individual are
        # 0..* references, so they are matched by jsonb containment rather than an
        # extracted column.
        "location"         => { type: :reference, multiple: true, jsonb_key: "location",
                                 ref_path: %w[location reference], target_type: "Location" },
        "participant"      => { type: :reference, multiple: true, jsonb_key: "participant",
                                 ref_path: %w[individual reference], target_type: "Practitioner",
                                 aliases: %w[practitioner] },
        # Encounter.appointment[] は 0..* の参照。この受診を生んだ予約を引く。
        # 予約側から見る場合は _revinclude=Encounter:appointment。
        "appointment"      => { type: :reference, multiple: true, jsonb_key: "appointment",
                                 ref_path: %w[reference], target_type: "Appointment" },
        "date"           => { type: :datetime, column: :period_start, end_column: :period_end },
        # date は期間の重なりで当たる(年をまたぐ入院は両方の年に出る)。date-start は
        # period.start だけを点として比べる(R5 の date-start と同じ。R4 には無い)。
        # 「その年度に始まった受診」を数えるのに使う。
        "date-start"     => { type: :datetime, column: :period_start },
        # hospitalization.admitSource(R4 に検索パラメータは無い。独自)。
        "admit-source"   => { type: :token },
        # ローカル拡張 encounter-ambulance(救急車で搬送されて入院。独自)。
        "ambulance"      => { type: :boolean, column: :ambulance }
      }.freeze
    end
  end
end
