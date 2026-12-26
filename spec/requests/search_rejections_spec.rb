require "rails_helper"

# Clauses that must never be skipped, whatever the handling preference: skipping
# them answers with -- or deletes -- more than the client asked for.
RSpec.describe "Rejected search clauses", type: :request do
  def create_resource(path, payload)
    post path, params: payload, as: :json
    expect(response).to have_http_status(:created), response.body
    JSON.parse(response.body)["id"]
  end

  let!(:mine) { create_resource("/Patient", valid_patient_payload("birthDate" => "1990-01-01")) }
  let!(:other) { create_resource("/Patient", valid_patient_payload("birthDate" => "1970-01-01")) }
  let!(:my_observation) { create_resource("/Observation", valid_observation_payload(subject_id: mine)) }
  let!(:other_observation) { create_resource("/Observation", valid_observation_payload(subject_id: other)) }

  def ids
    JSON.parse(response.body)["entry"].map { |entry| entry["resource"]["id"] }
  end

  def diagnostics
    JSON.parse(response.body)["issue"].first["diagnostics"]
  end

  describe "unreadable values" do
    [
      "date=2026-02-30", "date=ge2026-13-01", "date=2026/07/19", "date=202608-02-04", "date=10", "date=monday",
      "date=undefined", "date=2026-07-19,2026-02-30", "_lastUpdated=xxx",
      "subject.birthdate=1990-02-30", "patient.active=abc"
    ].each do |clause|
      it "answers 400 to Observation?#{clause}" do
        get "/Observation?#{clause}"

        expect(response).to have_http_status(:bad_request)
        expect(JSON.parse(response.body)["issue"].first["code"]).to eq("value")
        expect(diagnostics).to include(clause.split("=").first.split(".").last)
      end
    end

    it "sees them through _has" do
      get "/Patient?_has:Observation:patient:date=2026-02-30"
      expect(response).to have_http_status(:bad_request)
    end

    it "reads booleans as true or false only" do
      get "/Patient?active=abc"
      expect(response).to have_http_status(:bad_request)

      get "/Patient?active=true"
      expect(ids).to contain_exactly(mine, other)
      get "/Patient?active=http://terminology.hl7.org/CodeSystem/special-values|false"
      expect(ids).to be_empty
    end

    it "still accepts every FHIR date precision" do
      %w[2026 2026-07 2026-07-19 2026-07-19T10:00 2026-07-19T10:00:00 2026-07-19T10:00:00%2B09:00
         2026-07-19T01:00:00Z ge2026-07-19T01:00:00.000Z].each do |value|
        get "/Observation?date=#{value}"
        expect(response).to have_http_status(:ok), "#{value}: #{response.body}"
      end
    end

    it "ignores an empty value, as the spec has it" do
      get "/Observation?date=&patient=#{mine}"

      expect(response).to have_http_status(:ok)
      expect(ids).to eq([my_observation])
    end

    it "rejects them in the operations that take search parameters" do
      ["/Observation/$lastn?date=2026-02-30",
       "/Observation/$count-by?by=code&date=2026-02-30",
       "/Observation/$distinct-dates?date-param=date&date=2026-02-30",
       "/Observation/_history?date=2026-02-30"].each do |path|
        get path
        expect(response).to have_http_status(:bad_request), "#{path}: #{response.status}"
      end
    end
  end

  describe "modifiers" do
    it "supports :[type] on references" do
      get "/Observation?subject:Patient=#{mine}"
      expect(ids).to eq([my_observation])

      get "/Observation?subject:Patient=Patient/#{mine}"
      expect(ids).to eq([my_observation])
    end

    it "supports :[type] on repeating references" do
      derived = create_resource(
        "/Observation",
        valid_observation_payload(subject_id: mine, "derivedFrom" => [{ "reference" => "QuestionnaireResponse/qr-1" }])
      )

      get "/Observation?derived-from:QuestionnaireResponse=qr-1"
      expect(ids).to eq([derived])
      get "/Observation?derived-from:Observation=qr-1"
      expect(ids).to be_empty
    end

    it "matches nothing when the modifier and the value name different types" do
      get "/Observation?subject:Patient=Group/#{mine}"

      expect(response).to have_http_status(:ok)
      expect(ids).to be_empty
    end

    ["subject:Bogus=1", "date:not=2026-07-19", "code:bogus=718-7", "code:missing=maybe",
     "subject.family:bogus=x", "subject:Patient.bogus=x"].each do |clause|
      it "answers 400 to Observation?#{clause}" do
        get "/Observation?#{clause}"

        expect(response).to have_http_status(:bad_request)
        expect(JSON.parse(response.body)["issue"].first["code"]).to eq("not-supported")
      end
    end

    it "keeps ignoring unknown parameters, with or without a modifier" do
      ["bogus=1", "bogus:exact=1", "subject.bogus=1", "subject.bogus:exact=1"].each do |clause|
        get "/Observation?#{clause}"

        expect(response).to have_http_status(:ok), clause
        expect(ids).to contain_exactly(my_observation, other_observation)
      end
    end
  end

  describe "conditional criteria" do
    ["patient=PID&date=2026-02-30", "patient=PID&date=", "date=", "_lastUpdated=lt2026-13-01",
     "patient=PID&code=718-7,", "subject:Bogus=PID"].each do |criteria|
      it "deletes nothing for DELETE Observation?#{criteria}" do
        delete "/Observation?#{criteria.sub('PID', mine)}"

        expect(response).to have_http_status(:bad_request)
        expect(Observation.where(deleted: false).count).to eq(2)
      end
    end

    it "does not overwrite the one patient left when the unreadable condition is dropped" do
      put "/Patient?birthdate=1990-02-30&identifier=#{Patient.find(mine).content.dig('identifier', 0, 'value')}",
          params: valid_patient_payload("gender" => "female"), as: :json

      expect(response).to have_http_status(:bad_request)
      expect(Patient.find(mine).version_id).to eq(1)
    end

    it "does not return an unrelated patient for If-None-Exist" do
      delete "/Patient/#{other}"

      post "/Patient", params: valid_patient_payload, as: :json,
                       headers: { "If-None-Exist" => "birthdate=1970-02-30" }

      expect(response).to have_http_status(:bad_request)
    end
  end
end
