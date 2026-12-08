module Fhir
  module SearchDefinitions
    module Procedure
      # `date` searches performed[x] as a period: performedDateTime is a point
      # (start = end), performedPeriod is [start, end) with a nil end meaning
      # "still in progress". `eq` is containment, ge/le combine for overlap
      # (same rules as Encounter.date -- see Fhir::Search#period_fragment).
      PARAMS = {
        "identifier" => { type: :identifier },
        "status"     => { type: :token, column: :status },
        "category"   => { type: :token, column: :category_code },
        "code"       => { type: :token_or_text, text_column: :code_text },
        "subject"    => { type: :reference, column: :subject_reference,
                           target_type: "Patient", aliases: %w[patient] },
        "encounter"  => { type: :reference, column: :encounter_reference, target_type: "Encounter" },
        "date"       => { type: :datetime, column: :performed_time, end_column: :performed_end },
        # Procedure.basedOn は実施の元になった依頼(放射線検査オーダーのヘッダ)を指す。
        # カルテのオーダー表示が「その依頼の実施記録」を引くのに使う。型を省いた id は
        # 依頼とみなす(大半がそちらで、クリニカルパスのタスクが指す CarePlan は
        # 型付きの参照で書かれる)。
        "based-on"   => { type: :reference, multiple: true, jsonb_key: "basedOn",
                           ref_path: %w[reference], target_type: "ServiceRequest" },
        # Procedure.partOf は 1 回の実施に手技が複数付くとき、2 件目以降を 1 件目
        # (ハブ)にぶら下げる形。R4 では Observation / MedicationAdministration も
        # 参照できるが、束ねる側になるのは Procedure だけなので参照先を絞る。
        "part-of"    => { type: :reference, multiple: true, jsonb_key: "partOf",
                           ref_path: %w[reference], target_type: "Procedure" },
        # 標準外のローカル検索パラメータ。手技の結果のコード(Procedure.outcome)。植込み機器の
        # 取り出しの区分(不具合など)で横断して引くのに使う。
        "outcome"    => { type: :token },
        # 標準外のローカル検索パラメータ。Procedure.focalDevice.manipulated は手技が
        # 扱った機器(留置した管など)。機器から「それを入れた手技」を引くのに使う。
        "focal-device" => { type: :reference, multiple: true, jsonb_key: "focalDevice",
                             ref_path: %w[manipulated reference], target_type: "Device" }
      }.freeze
    end
  end
end
