module Fhir
  module SearchDefinitions
    module Observation
      # 測定値が対象とする病名(プロブレム)。Composition / QuestionnaireResponse と
      # 同じ理由(base に対象疾患を表す要素が無い)でルート直下の拡張に置かれる。
      PROBLEM_EXTENSION_URL = "http://fhir-client.local/StructureDefinition/observation-problem".freeze

      # component[] の 1 要素の中の、コードと数値の場所(Fhir::Search#component_fragment)。
      COMPONENT = { array: "component", concept: "code", value: "valueQuantity" }.freeze

      PARAMS = {
        "identifier" => { type: :identifier },
        "status"     => { type: :token, column: :status },
        "category"   => { type: :token, column: :category_code },
        "code"       => { type: :token_or_text, text_column: :code_text },
        "subject"    => { type: :reference, column: :subject_reference,
                           target_type: "Patient", aliases: %w[patient] },
        "encounter"  => { type: :reference, column: :encounter_reference, target_type: "Encounter" },
        "date"       => { type: :datetime, column: :effective_time },
        # 数値の測定値(valueQuantity.value)。データ抽出の「HbA1c 8 以上」のような条件に使う。
        # component の値(血圧など)は component-value-quantity / combo-value-quantity で引く。
        "value-quantity" => { type: :quantity, column: :value_quantity, value_key: "valueQuantity" },
        # コード化された測定値(valueCodeableConcept)。輸血副作用の「なし / あり」のような区分の値で引く。
        "value-concept"  => { type: :token },
        # 標準外のローカル検索パラメータ。判定(interpretation。基準値外の H / L、薬剤感受性の S / I / R)で引く。
        # 「感受性でなかった結果」「異常と判定された結果」だけを読むのに使う。
        "interpretation" => { type: :token },
        # component[] のコードと値(血圧の収縮期・拡張期など)。combo-* は「リソース直下か
        # component のどちらか」。
        "component-code" => { type: :token },
        "combo-code"     => { type: :token },
        "component-value-quantity" => { type: :quantity, component: COMPONENT },
        "combo-value-quantity"     => { type: :quantity, column: :value_quantity, value_key: "valueQuantity",
                                        component: COMPONENT },
        # composite: `コード$値` の組。「HbA1c が 8 以上」を 1 つの条件として渡せるので、
        # カンマの OR(A が 8 以上 または B が 100 以上)が書ける。component-* は同じ
        # component 要素の中でコードと値の両方を見る。
        "code-value-quantity"           => { type: :composite, parts: %w[code value-quantity] },
        "component-code-value-quantity" => { type: :composite, component: COMPONENT },
        "combo-code-value-quantity"     => { type: :composite, parts: %w[code value-quantity],
                                             component: COMPONENT },
        # Observation.partOf は「どの実施に伴って測った値か」を指す(放射線検査の
        # 被曝線量)。R4 の参照先は投薬・撮影など複数あるが、実際に束ねているのは
        # Procedure なので参照先を絞る。
        "part-of"    => { type: :reference, multiple: true, jsonb_key: "partOf",
                           ref_path: %w[reference], target_type: "Procedure" },
        # Observation.basedOn は測定の元になった依頼。看護指示の観察項目の実施記録は
        # 指示(ServiceRequest)を、クリニカルパスの評価は計画(CarePlan)を指す。
        # 型を省いた id は依頼とみなす(Procedure.based-on と同じ)。
        "based-on"   => { type: :reference, multiple: true, jsonb_key: "basedOn",
                           ref_path: %w[reference], target_type: "ServiceRequest" },
        # Observation.derivedFrom は「この値の元になった記録」。テンプレート回答
        # (QuestionnaireResponse)から抽出した Observation が回答を指すので、回答を
        # 更新・削除する側が「前回この回答から作った Observation」を引くのに使う。
        # R4 の参照先は多いが、抽出元として書かれるのは回答だけなので絞る。
        "derived-from" => { type: :reference, multiple: true, jsonb_key: "derivedFrom",
                             ref_path: %w[reference], target_type: "QuestionnaireResponse" },
        # Observation.performer(R4 標準)。素の id は Practitioner とみなす。
        "performer"  => { type: :reference, multiple: true, jsonb_key: "performer",
                           ref_path: %w[reference], target_type: "Practitioner" },
        # Observation.device(R4 標準、0..1)。抽出列を持たないので content の
        # オブジェクトを包含で引く(object: true)。
        "device"     => { type: :reference, multiple: true, object: true, jsonb_key: "device",
                           ref_path: %w[reference], target_type: "Device" },
        # Observation.focus(R4 標準)。参照先は Any なので、型付きの参照で引く。
        # 素の id は Device とみなす(機器の点検記録が機器を指す使い方)。
        "focus"      => { type: :reference, multiple: true, jsonb_key: "focus",
                           ref_path: %w[reference], target_type: "Device" },
        # 標準外のローカル検索パラメータ。base に対象疾患を表す要素が無いので
        # ルート直下の拡張を引く(extension[] は他の拡張と配列を共有するので url も
        # 一致条件に入れる)。診療記録は標準の Composition:entry で引けるため、
        # 同じ絞り込みでもこちらだけがローカルのままになっている。
        "problem"    => { type: :reference, multiple: true, jsonb_key: "extension",
                           ref_path: %w[valueReference reference], target_type: "Condition",
                           element_match: { "url" => PROBLEM_EXTENSION_URL } },
        # 記録した診療科。オーダーの依頼科と同じローカル拡張(order-department)を引く。
        "department" => { type: :reference, multiple: true, jsonb_key: "extension",
                           ref_path: %w[valueReference reference], target_type: "Organization",
                           element_match: { "url" => ServiceRequest::DEPARTMENT_EXTENSION_URL } }
      }.freeze
    end
  end
end
