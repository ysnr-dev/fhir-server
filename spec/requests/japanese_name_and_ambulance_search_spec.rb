require "rails_helper"

# fhir-client の上流要望 C-12(氏名検索のかな正規化)と C-20(救急搬送の件数)。
RSpec.describe "Kana-folded name search and Encounter ambulance search", type: :request do
  let(:strict) { { "Prefer" => "handling=strict" } }

  def create_resource(type, payload)
    post "/#{type}", params: payload, as: :json
    expect(response).to have_http_status(:created), response.body
    JSON.parse(response.body)["id"]
  end

  def ids(path, params)
    get path, params: params, headers: strict
    expect(response).to have_http_status(:ok), response.body
    JSON.parse(response.body)["entry"].to_a.map { |entry| entry["resource"]["id"] }
  end

  def total(path, params)
    get path, params: params.merge("_summary" => "count"), headers: strict
    expect(response).to have_http_status(:ok), response.body
    JSON.parse(response.body)["total"]
  end

  describe "name" do
    def names(family, given, kana_family, kana_given)
      [{ "use" => "official", "family" => family, "given" => [given] },
       { "extension" => [{ "url" => "http://hl7.org/fhir/StructureDefinition/iso21090-EN-representation",
                           "valueCode" => "SYL" }],
         "family" => kana_family, "given" => [kana_given] }]
    end

    let!(:yamada) { create_resource("Patient", valid_patient_payload("name" => names("山田", "太郎", "ヤマダ", "タロウ"))) }
    let!(:sato) { create_resource("Patient", valid_patient_payload("name" => names("佐藤", "花子", "サトウ", "ハナコ"))) }

    it "finds a katakana reading typed in hiragana or half-width kana" do
      expect(ids("/Patient", "name" => "やまだ")).to eq([yamada])
      expect(ids("/Patient", "name" => "ﾔﾏﾀﾞ")).to eq([yamada])
      expect(ids("/Patient", "name" => "ヤマダ")).to eq([yamada])
      expect(ids("/Patient", "name" => "たろう")).to eq([yamada])
    end

    it "finds the family and given name typed without a space between them" do
      expect(ids("/Patient", "name" => "やまだたろう")).to eq([yamada])
      expect(ids("/Patient", "name" => "山田太郎")).to eq([yamada])
      expect(ids("/Patient", "name" => "ヤマダタ")).to eq([yamada])
      expect(ids("/Patient", "name" => "やまだはなこ")).to be_empty
    end

    it "still matches the kanji name and keeps the modifiers" do
      expect(ids("/Patient", "name" => "山田")).to eq([yamada])
      expect(ids("/Patient", "name:exact" => "さとう")).to eq([sato])
      expect(ids("/Patient", "name:exact" => "さと")).to be_empty
      expect(ids("/Patient", "name:contains" => "なこ")).to eq([sato])
    end

    it "folds the name of a name.text entry with a full-width space" do
      text_only = create_resource("Patient", valid_patient_payload("name" => [{ "text" => "田中　ひろし" }]))

      expect(ids("/Patient", "name" => "田中ヒロシ")).to eq([text_only])
      expect(ids("/Patient", "name" => "田中 ひろし")).to eq([text_only])
    end

    it "applies to Practitioner as well" do
      doctor = create_resource("Practitioner", valid_practitioner_payload("name" => names("高橋", "健", "タカハシ", "ケン")))

      expect(ids("/Practitioner", "name" => "たかはし")).to eq([doctor])
      expect(ids("/Practitioner", "name" => "たかはしけん")).to eq([doctor])
    end
  end

  describe "Encounter admit-source, ambulance and date-start" do
    let(:arrival_system) { "http://fhir-client.local/CodeSystem/emergency-arrival-mode" }
    let(:ambulance_url) { "http://fhir-client.local/StructureDefinition/encounter-ambulance" }

    def create_encounter(start:, finish: nil, arrival: nil, ambulance: nil)
      payload = valid_encounter_payload("period" => { "start" => start, "end" => finish })
      payload["period"].compact!
      if arrival
        payload["hospitalization"] = { "admitSource" => { "coding" => [{ "system" => arrival_system, "code" => arrival }] } }
      end
      payload["extension"] = [{ "url" => ambulance_url, "valueBoolean" => ambulance }] unless ambulance.nil?
      create_resource("Encounter", payload)
    end

    let!(:by_ambulance) { create_encounter(start: "2026-05-01T10:00:00+09:00", arrival: "ambulance", ambulance: true) }
    let!(:by_heli) { create_encounter(start: "2026-06-01T10:00:00+09:00", arrival: "doctor-heli") }
    let!(:walk_in) { create_encounter(start: "2026-06-02T10:00:00+09:00", arrival: "walk-in", ambulance: false) }
    # 前年度に始まり、年度をまたいで続いた受診。
    let!(:carried_over) do
      create_encounter(start: "2026-03-20T10:00:00+09:00", finish: "2026-04-10T10:00:00+09:00",
                       arrival: "ambulance", ambulance: true)
    end

    it "matches the admit source by system|code, OR-ing the values" do
      expect(ids("/Encounter", "admit-source" => "#{arrival_system}|ambulance")).to contain_exactly(by_ambulance, carried_over)
      expect(ids("/Encounter", "admit-source" => "#{arrival_system}|ambulance,#{arrival_system}|doctor-heli"))
        .to contain_exactly(by_ambulance, by_heli, carried_over)
    end

    it "matches the ambulance extension" do
      expect(ids("/Encounter", "ambulance" => "true")).to contain_exactly(by_ambulance, carried_over)
      expect(ids("/Encounter", "ambulance" => "false")).to eq([walk_in])
      expect(ids("/Encounter", "ambulance:missing" => "true")).to eq([by_heli])
    end

    it "compares only the start with date-start, unlike the overlapping date" do
      year = "date-start=ge2026-04-01&date-start=le2027-03-31"

      expect(ids("/Encounter?#{year}", {})).to contain_exactly(by_ambulance, by_heli, walk_in)
      expect(ids("/Encounter?date=ge2026-04-01&date=le2027-03-31", {}))
        .to contain_exactly(by_ambulance, by_heli, walk_in, carried_over)
      expect(total("/Encounter?#{year}", "ambulance" => "true")).to eq(1)
      expect(total("/Encounter?#{year}",
                   "admit-source" => "#{arrival_system}|ambulance,#{arrival_system}|doctor-heli")).to eq(2)
    end

    it "drops the admit source and the flag when they are removed on update" do
      payload = valid_encounter_payload("id" => by_ambulance, "period" => { "start" => "2026-05-01T10:00:00+09:00" })
      put "/Encounter/#{by_ambulance}", params: payload, as: :json
      expect(response).to have_http_status(:ok), response.body

      expect(ids("/Encounter", "admit-source" => "#{arrival_system}|ambulance")).to eq([carried_over])
      expect(ids("/Encounter", "ambulance" => "true")).to eq([carried_over])
    end
  end
end
