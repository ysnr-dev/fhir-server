require "rails_helper"

RSpec.describe "Search modifiers and composite parameters", type: :request do
  let(:strict) { { "Prefer" => "handling=strict" } }
  let(:loinc) { "http://loinc.org" }
  let(:ucum) { "http://unitsofmeasure.org" }

  def create_patient(overrides = {})
    post "/Patient", params: valid_patient_payload(overrides), as: :json
    expect(response).to have_http_status(:created), response.body
    JSON.parse(response.body)["id"]
  end

  def create_observation(patient_id, overrides = {})
    post "/Observation", params: valid_observation_payload(subject_id: patient_id, **overrides), as: :json
    expect(response).to have_http_status(:created), response.body
    JSON.parse(response.body)["id"]
  end

  def blood_pressure(patient_id, systolic:, diastolic:)
    payload = valid_observation_payload(subject_id: patient_id).except("valueQuantity").merge(
      "code" => { "coding" => [{ "system" => loinc, "code" => "85354-9", "display" => "Blood pressure panel" }] },
      "component" => [
        { "code" => { "coding" => [{ "system" => loinc, "code" => "8480-6" }] },
          "valueQuantity" => { "value" => systolic, "unit" => "mmHg", "system" => ucum, "code" => "mm[Hg]" } },
        { "code" => { "coding" => [{ "system" => loinc, "code" => "8462-4" }] },
          "valueQuantity" => { "value" => diastolic, "unit" => "mmHg", "system" => ucum, "code" => "mm[Hg]" } }
      ]
    )
    post "/Observation", params: payload, as: :json
    expect(response).to have_http_status(:created), response.body
    JSON.parse(response.body)["id"]
  end

  def search(path, params)
    get path, params: params, headers: strict
    expect(response).to have_http_status(:ok), response.body
    JSON.parse(response.body)["entry"].to_a.map { |entry| entry["resource"]["id"] }
  end

  describe "identifier:of-type and identifier:text" do
    let(:type_system) { "http://terminology.hl7.org/CodeSystem/v2-0203" }

    it "matches the identifier's type and value on the same Identifier" do
      mr = create_patient("identifier" => [
        { "system" => "urn:oid:1.2.392.100495.20.3.51.11311234567", "value" => "MR-1",
          "type" => { "coding" => [{ "system" => type_system, "code" => "MR" }], "text" => "カルテ番号" } }
      ])
      # Same value under a different type, and the MR type on a different value.
      create_patient("identifier" => [
        { "system" => "urn:oid:1.2.392.100495.20.3.51.11311234567", "value" => "MR-1",
          "type" => { "coding" => [{ "system" => type_system, "code" => "PPN" }] } },
        { "system" => "urn:oid:1.2.392.100495.20.3.51.11311234567", "value" => "MR-2",
          "type" => { "coding" => [{ "system" => type_system, "code" => "MR" }] } }
      ])

      expect(search("/Patient", "identifier:of-type" => "#{type_system}|MR|MR-1")).to eq([mr])
      expect(search("/Patient", "identifier:of-type" => "#{type_system}|MR|nope")).to eq([])
      # All three parts are required.
      expect(search("/Patient", "identifier:of-type" => "MR-1")).to eq([])
      expect(search("/Patient", "identifier:text" => "カルテ")).to eq([mr])
    end
  end

  describe "token :text" do
    it "matches CodeableConcept.text and Coding.display by case-insensitive prefix" do
      patient = create_patient
      hemoglobin = create_observation(patient)
      create_observation(patient, "code" => {
        "coding" => [{ "system" => loinc, "code" => "4548-4", "display" => "HbA1c" }], "text" => "HbA1c"
      })

      expect(search("/Observation", "code:text" => "hemoglobin")).to eq([hemoglobin])
      expect(search("/Observation", "code:text" => "ヘモ")).to eq([hemoglobin])
      expect(search("/Observation", "category:text" => "lab").size).to eq(2)
      expect(search("/Observation", "code:text" => "100%")).to eq([])
    end

    it "is rejected on a primitive code, which has no text" do
      get "/Observation", params: { "status:text" => "final" }, headers: strict

      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "reference :identifier" do
    it "matches the logical identifier carried in the Reference itself" do
      patient = create_patient
      mrn = { "system" => "urn:example:order", "value" => "ORD-1" }
      logical = create_observation(patient, "basedOn" => [{ "identifier" => mrn }])
      create_observation(patient, "basedOn" => [{ "identifier" => mrn.merge("value" => "ORD-2") }])
      no_system = create_observation(patient, "basedOn" => [{ "identifier" => { "value" => "ORD-1" } }])
      enc = create_observation(patient, "encounter" => { "identifier" => { "system" => "urn:example:visit", "value" => "V-1" } })

      expect(search("/Observation", "based-on:identifier" => "urn:example:order|ORD-1")).to eq([logical])
      expect(search("/Observation", "based-on:identifier" => "ORD-1")).to contain_exactly(logical, no_system)
      expect(search("/Observation", "based-on:identifier" => "|ORD-1")).to eq([no_system])
      expect(search("/Observation", "based-on:identifier" => "urn:example:order|").size).to eq(2)
      expect(search("/Observation", "encounter:identifier" => "urn:example:visit|V-1")).to eq([enc])
      expect(search("/Observation", "encounter:identifier" => "|V-1")).to eq([])
    end
  end

  describe "component / combo / composite parameters on Observation" do
    it "asks code and value of the SAME component" do
      patient = create_patient
      high = blood_pressure(patient, systolic: 150, diastolic: 80)
      normal = blood_pressure(patient, systolic: 120, diastolic: 95)
      hemoglobin = create_observation(patient)

      systolic = "#{loinc}|8480-6"
      expect(search("/Observation", "component-code" => systolic)).to contain_exactly(high, normal)
      expect(search("/Observation", "combo-code" => "8480-6,718-7")).to contain_exactly(high, normal, hemoglobin)
      expect(search("/Observation", "component-value-quantity" => "ge140")).to eq([high])
      expect(search("/Observation", "component-value-quantity" => "ge140||mmHg")).to eq([high])
      expect(search("/Observation", "component-value-quantity" => "ge140|#{ucum}|g")).to eq([])
      expect(search("/Observation", "combo-value-quantity" => "lt20")).to eq([hemoglobin])

      # Both have a component below 100 (the diastolic), but not the systolic one.
      expect(search("/Observation", "component-code-value-quantity" => "#{systolic}$lt100")).to eq([])
      expect(search("/Observation", "component-code-value-quantity" => "#{systolic}$ge140")).to eq([high])
      expect(search("/Observation", "component-code-value-quantity" => "8480-6$ge140|#{ucum}|mm[Hg]")).to eq([high])
      expect(search("/Observation", "component-code-value-quantity" => "#{systolic}$lt100,#{loinc}|8462-4$ge90")).to eq([normal])
      expect(search("/Observation", "component-code-value-quantity" => "bogus")).to eq([])
    end

    it "pairs code and value per comma-separated alternative (code-value-quantity / combo)" do
      patient = create_patient
      low = create_observation(patient, "valueQuantity" => { "value" => 9.0 })
      ok = create_observation(patient)
      bp = blood_pressure(patient, systolic: 150, diastolic: 80)

      hgb = "#{loinc}|718-7"
      expect(search("/Observation", "code-value-quantity" => "#{hgb}$lt10")).to eq([low])
      expect(search("/Observation", "code-value-quantity" => "#{hgb}$lt10||g/dL")).to eq([low])
      expect(search("/Observation", "code-value-quantity" => "#{hgb}$lt10,#{hgb}$gt13")).to contain_exactly(low, ok)
      expect(search("/Observation", "code-value-quantity" => "#{loinc}|0000$lt10")).to eq([])
      expect(search("/Observation", "combo-code-value-quantity" => "#{hgb}$lt10,#{loinc}|8480-6$ge140"))
        .to contain_exactly(low, bp)
    end

    it "finds a coded value by value-concept" do
      patient = create_patient
      reaction = "http://example.org/reaction"
      coded = lambda do |code|
        payload = valid_observation_payload(subject_id: patient).except("valueQuantity").merge(
          "valueCodeableConcept" => { "coding" => [{ "system" => reaction, "code" => code }] }
        )
        post "/Observation", params: payload, as: :json
        expect(response).to have_http_status(:created), response.body
        JSON.parse(response.body)["id"]
      end
      present = coded.call("present")
      none = coded.call("none")
      quantity = create_observation(patient)

      expect(search("/Observation", "value-concept" => "#{reaction}|present")).to eq([present])
      expect(search("/Observation", "value-concept" => "present,none")).to contain_exactly(present, none)
      expect(search("/Observation", "value-concept:missing" => "true")).to eq([quantity])
    end

    it "finds a flagged result by interpretation" do
      patient = create_patient
      v3 = "http://terminology.hl7.org/CodeSystem/v3-ObservationInterpretation"
      flagged = lambda do |code|
        payload = valid_observation_payload(subject_id: patient).merge(
          "interpretation" => [{ "coding" => [{ "system" => v3, "code" => code }] }]
        )
        post "/Observation", params: payload, as: :json
        expect(response).to have_http_status(:created), response.body
        JSON.parse(response.body)["id"]
      end
      resistant = flagged.call("R")
      intermediate = flagged.call("I")
      susceptible = flagged.call("S")
      unflagged = create_observation(patient)

      expect(search("/Observation", "interpretation" => "#{v3}|R")).to eq([resistant])
      expect(search("/Observation", "interpretation" => "I,R")).to contain_exactly(resistant, intermediate)
      expect(search("/Observation", "interpretation:not" => "S")).to contain_exactly(resistant, intermediate, unflagged)
      expect(search("/Observation", "interpretation:missing" => "true")).to eq([unflagged])
    end

    it "rejects :missing and _sort on a composite under strict handling" do
      get "/Observation", params: { "code-value-quantity:missing" => "true" }, headers: strict
      expect(response).to have_http_status(:bad_request)

      get "/Observation", params: { _sort: "code-value-quantity" }, headers: strict
      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "token :below (code prefix)" do
    let(:icd10) { "http://jpfhir.jp/fhir/core/mhlw/CodeSystem/ICD10-2013-full" }
    let(:other) { "http://example.org/other-codes" }
    let(:patient_id) { create_patient }

    def create_condition(system, code)
      payload = valid_condition_payload(subject_id: patient_id).merge(
        "code" => { "coding" => [{ "system" => system, "code" => code }], "text" => "E11 という文字を含む病名" }
      )
      post "/Condition", params: payload, as: :json
      expect(response).to have_http_status(:created), response.body
      JSON.parse(response.body)["id"]
    end

    let!(:e11) { create_condition(icd10, "E11") }
    let!(:e119) { create_condition(icd10, "E119") }
    let!(:e12) { create_condition(icd10, "E12") }
    let!(:foreign) { create_condition(other, "E11X") }
    let!(:wildcard) { create_condition(other, "E1_Z") }

    it "matches codes starting with the value, in any system" do
      expect(search("/Condition", "code:below" => "E11")).to contain_exactly(e11, e119, foreign)
    end

    it "compares the system exactly when one is given" do
      expect(search("/Condition", "code:below" => "#{icd10}|E11")).to contain_exactly(e11, e119)
      expect(search("/Condition", "code:below" => "#{icd10}|")).to contain_exactly(e11, e119, e12)
    end

    it "ORs comma values and is case-sensitive" do
      expect(search("/Condition", "code:below" => "E119,E12")).to contain_exactly(e119, e12)
      expect(search("/Condition", "code:below" => "e11")).to eq([])
    end

    it "treats LIKE wildcards in the value literally" do
      expect(search("/Condition", "code:below" => "E1_")).to contain_exactly(wildcard)
      expect(search("/Condition", "code:below" => "E%")).to eq([])
    end

    it "does not fall back to the free-text side of a token_or_text param" do
      expect(search("/Condition", "code:below" => "E11 と")).to eq([])
    end

    it "works on plain token params and at the end of a chain" do
      expect(search("/Condition", "clinical-status:below" => "act")).to include(e11, e12)
      expect(search("/Condition", "clinical-status:below" => "res")).to eq([])
      get "/Patient", params: { "_has:Condition:subject:code:below" => "E119" }, headers: strict
      expect(response).to have_http_status(:ok), response.body
      expect(JSON.parse(response.body)["entry"].map { |e| e["resource"]["id"] }).to eq([patient_id])
    end

    it "is rejected on _id and on non-token params" do
      get "/Condition", params: { "_id:below" => "a" }, headers: strict
      expect(response).to have_http_status(:bad_request)
      get "/Condition", params: { "subject:below" => "Patient/1" }, headers: strict
      expect(response).to have_http_status(:bad_request)
    end
  end
end
