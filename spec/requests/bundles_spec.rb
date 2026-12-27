require "rails_helper"

RSpec.describe "Bundles", type: :request do
  describe "POST / (transaction)" do
    it "creates a Patient and a MedicationRequest that references it via urn:uuid" do
      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            "fullUrl" => "urn:uuid:p1",
            "resource" => valid_patient_payload,
            "request" => { "method" => "POST", "url" => "Patient" }
          },
          {
            "fullUrl" => "urn:uuid:mr1",
            "resource" => {
              "resourceType" => "MedicationRequest",
              "identifier" => [{ "system" => "http://example.org/mr", "value" => "1" }],
              "status" => "active",
              "intent" => "order",
              "medicationCodeableConcept" => { "text" => "アムロジピン錠5mg" },
              "subject" => { "reference" => "urn:uuid:p1" },
              "authoredOn" => "2026-07-19T10:00:00+09:00"
            },
            "request" => { "method" => "POST", "url" => "MedicationRequest" }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body["resourceType"]).to eq("Bundle")
      expect(body["type"]).to eq("transaction-response")
      expect(body["entry"].size).to eq(2)
      expect(body["entry"][0]["response"]["status"]).to start_with("201")
      expect(body["entry"][1]["response"]["status"]).to start_with("201")

      patient_id = body["entry"][0]["resource"]["id"]
      medication_request = body["entry"][1]["resource"]
      expect(medication_request["subject"]["reference"]).to eq("Patient/#{patient_id}")

      # Persisted correctly, independent of the response body.
      get "/MedicationRequest/#{medication_request['id']}"
      expect(JSON.parse(response.body)["subject"]["reference"]).to eq("Patient/#{patient_id}")
    end

    it "resolves urn:uuid references regardless of entry array order" do
      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            # References a fullUrl declared LATER in the array.
            "resource" => {
              "resourceType" => "MedicationRequest",
              "identifier" => [{ "system" => "http://example.org/mr", "value" => "2" }],
              "status" => "active",
              "intent" => "order",
              "medicationCodeableConcept" => { "text" => "Drug" },
              "subject" => { "reference" => "urn:uuid:later-patient" },
              "authoredOn" => "2026-07-19T10:00:00+09:00"
            },
            "request" => { "method" => "POST", "url" => "MedicationRequest" }
          },
          {
            "fullUrl" => "urn:uuid:later-patient",
            "resource" => valid_patient_payload,
            "request" => { "method" => "POST", "url" => "Patient" }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      patient_id = body["entry"][1]["resource"]["id"]
      expect(body["entry"][0]["resource"]["subject"]["reference"]).to eq("Patient/#{patient_id}")
    end

    it "applies FHIR processing order (DELETE before POST) regardless of entry array order" do
      post "/Questionnaire", params: valid_questionnaire_payload, as: :json
      old_id = JSON.parse(response.body)["id"]

      # A Questionnaire's url/version is unique, so the POST listed first can
      # only succeed if the DELETE has already run.
      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          { "resource" => valid_questionnaire_payload, "request" => { "method" => "POST", "url" => "Questionnaire" } },
          { "request" => { "method" => "DELETE", "url" => "Questionnaire/#{old_id}" } }
        ]
      }, as: :json

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["entry"].map { |e| e["response"]["status"].to_i }).to eq([201, 204])
    end

    it "rolls back the entire transaction when any entry fails validation" do
      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            "resource" => valid_patient_payload(identifier: [
                                                   { "system" => "urn:oid:1.2.392.100495.20.3.51", "value" => "ROLLBACK-TEST" }
                                                 ]),
            "request" => { "method" => "POST", "url" => "Patient" }
          },
          {
            # Missing required status/intent/subject/authoredOn -> 422
            "resource" => { "resourceType" => "MedicationRequest", "medicationCodeableConcept" => { "text" => "Drug" } },
            "request" => { "method" => "POST", "url" => "MedicationRequest" }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      body = JSON.parse(response.body)
      expect(body["resourceType"]).to eq("OperationOutcome")
      expect(body["issue"].first["expression"].first).to eq("Bundle.entry[1]")

      get "/Patient", params: { identifier: "ROLLBACK-TEST" }
      expect(JSON.parse(response.body)["total"]).to eq(0)
    end

    # An Attachment.url can point at another entry the same way a
    # Reference.reference does -- how an image is attached to a Questionnaire
    # item via the questionnaire-itemMedia extension.
    it "resolves a urn:uuid in Attachment.url to the created Binary" do
      item_media_url = "http://hl7.org/fhir/StructureDefinition/questionnaire-itemMedia"

      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            "fullUrl" => "urn:uuid:schema-image",
            "resource" => valid_binary_payload(contentType: "image/png", data: Base64.strict_encode64("fakepng")),
            "request" => { "method" => "POST", "url" => "Binary" }
          },
          {
            "resource" => valid_questionnaire_payload(
              item: [
                {
                  "linkId" => "q1",
                  "type" => "string",
                  "text" => "所見",
                  "extension" => [
                    {
                      "url" => item_media_url,
                      "valueAttachment" => { "contentType" => "image/png", "url" => "urn:uuid:schema-image" }
                    }
                  ]
                }
              ]
            ),
            "request" => { "method" => "POST", "url" => "Questionnaire" }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      binary_id = body["entry"][0]["resource"]["id"]
      questionnaire = body["entry"][1]["resource"]

      attachment = questionnaire["item"][0]["extension"].first
      expect(attachment["url"]).to eq(item_media_url), "the extension's own url must not be rewritten"
      expect(attachment["valueAttachment"]["url"]).to eq("Binary/#{binary_id}")

      # Persisted correctly, independent of the response body.
      get "/Questionnaire/#{questionnaire['id']}"
      persisted = JSON.parse(response.body)["item"][0]["extension"].first["valueAttachment"]
      expect(persisted["url"]).to eq("Binary/#{binary_id}")
    end

    # ifMatch carries an ETag ("W/\"1\""), the same shape as the If-Match
    # header; a matching one must let the entry through.
    it "applies a PUT entry whose ifMatch ETag matches the current version" do
      post "/Questionnaire", params: valid_questionnaire_payload, as: :json
      questionnaire = JSON.parse(response.body)
      expect(questionnaire["meta"]["versionId"]).to eq("1")

      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            "resource" => questionnaire.merge("title" => "更新後"),
            "request" => { "method" => "PUT", "url" => "Questionnaire/#{questionnaire['id']}", "ifMatch" => 'W/"1"' }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["entry"][0]["response"]["status"]).to start_with("200")

      get "/Questionnaire/#{questionnaire['id']}"
      expect(JSON.parse(response.body)["title"]).to eq("更新後")
    end

    it "rolls back a created Binary when a PUT entry's ifMatch is stale" do
      post "/Questionnaire", params: valid_questionnaire_payload, as: :json
      questionnaire = JSON.parse(response.body)

      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            "fullUrl" => "urn:uuid:orphan-candidate",
            "resource" => valid_binary_payload(contentType: "image/png", data: Base64.strict_encode64("fakepng")),
            "request" => { "method" => "POST", "url" => "Binary" }
          },
          {
            "resource" => questionnaire.merge("title" => "更新後"),
            "request" => { "method" => "PUT", "url" => "Questionnaire/#{questionnaire['id']}", "ifMatch" => 'W/"99"' }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:precondition_failed)
      body = JSON.parse(response.body)
      expect(body["issue"].first["expression"].first).to eq("Bundle.entry[1]")

      # The image must not survive as an orphan, and the update must not apply.
      get "/Questionnaire/#{questionnaire['id']}"
      expect(JSON.parse(response.body)["title"]).to eq(questionnaire["title"])
      expect(Binary.count).to eq(0)
    end

    it "returns 422 for an unsupported Bundle.type" do
      post "/", params: { "resourceType" => "Bundle", "type" => "document", "entry" => [] }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "returns 422 when entry is empty" do
      post "/", params: { "resourceType" => "Bundle", "type" => "transaction", "entry" => [] }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "POST / (batch)" do
    it "processes entries independently, allowing partial success" do
      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "batch",
        "entry" => [
          {
            "resource" => valid_patient_payload,
            "request" => { "method" => "POST", "url" => "Patient" }
          },
          {
            "request" => { "method" => "GET", "url" => "Patient/does-not-exist" }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body["type"]).to eq("batch-response")
      expect(body["entry"][0]["response"]["status"]).to start_with("201")
      expect(body["entry"][0]["resource"]["resourceType"]).to eq("Patient")
      expect(body["entry"][1]["response"]["status"]).to start_with("404")
      expect(body["entry"][1]["response"]["outcome"]["resourceType"]).to eq("OperationOutcome")

      # The successful entry is NOT rolled back by the other entry's failure.
      created_id = body["entry"][0]["resource"]["id"]
      get "/Patient/#{created_id}"
      expect(response).to have_http_status(:ok)
    end

    it "applies repeated (AND) parameters in a GET entry's query string" do
      post "/Patient", params: valid_patient_payload(birthDate: "1970-01-01"), as: :json
      post "/Patient", params: valid_patient_payload(birthDate: "1990-01-01"), as: :json

      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "batch",
        "entry" => [
          { "request" => { "method" => "GET", "url" => "Patient?birthdate=ge1985-01-01&birthdate=le1995-01-01" } }
        ]
      }, as: :json

      expect(response).to have_http_status(:ok)
      entry_bundle = JSON.parse(response.body)["entry"].first["resource"]
      expect(entry_bundle["total"]).to eq(1)
      expect(entry_bundle["entry"].first["resource"]["birthDate"]).to eq("1990-01-01")
    end
  end

  describe "entry urls naming another interaction" do
    let!(:patient_id) do
      post "/Patient", params: valid_patient_payload, as: :json
      JSON.parse(response.body)["id"]
    end

    def run_entry(type, entry)
      post "/", params: { "resourceType" => "Bundle", "type" => type, "entry" => [entry] }, as: :json
    end

    ["Patient/ID/_history", "Patient/ID/_history/1", "Patient/ID/$everything", "Patient/ID/Observation?code=718-7",
     "Observation/$lastn", "Patient/_history"].each do |url|
      it "rejects GET #{url} instead of answering with something else" do
        run_entry("batch", "request" => { "method" => "GET", "url" => url.sub("ID", patient_id) })

        entry = JSON.parse(response.body)["entry"].first
        expect(entry["response"]["status"]).to start_with("400")
        expect(entry["response"]["outcome"]["issue"].first["code"]).to eq("not-supported")
        expect(entry).not_to have_key("resource")
      end
    end

    it "does not delete the patient named at the start of a longer url" do
      run_entry("transaction", "request" => { "method" => "DELETE", "url" => "Patient/#{patient_id}/Observation?code=718-7" })

      expect(response).to have_http_status(:bad_request)
      expect(Patient.find(patient_id)).not_to be_deleted
    end

    it "does not store the resource sent to $validate" do
      run_entry("batch", "resource" => valid_patient_payload, "request" => { "method" => "POST", "url" => "Patient/$validate" })

      expect(JSON.parse(response.body)["entry"].first["response"]["status"]).to start_with("400")
      expect(Patient.count).to eq(1)
    end
  end

  describe "a transaction writing the same resource twice" do
    def create_patient(mrn = "dup-1")
      post "/Patient", params: patient(mrn), as: :json
      JSON.parse(response.body)["id"]
    end

    def patient(mrn, **overrides)
      valid_patient_payload(overrides).merge("identifier" => [{ "system" => "http://example.org/mrn", "value" => mrn }])
    end

    def entry(method, url, resource = nil, **request)
      { "resource" => resource, "request" => { "method" => method, "url" => url }.merge(request.transform_keys(&:to_s)) }.compact
    end

    def patch_entry(id)
      patch = [{ "op" => "replace", "path" => "/gender", "value" => "female" }]
      entry("PATCH", "Patient/#{id}", {
        "resourceType" => "Binary", "contentType" => "application/json-patch+json", "data" => Base64.strict_encode64(patch.to_json)
      })
    end

    def submit(*entries, type: "transaction")
      post "/", params: { "resourceType" => "Bundle", "type" => type, "entry" => entries }, as: :json
    end

    def expect_repeat(reference, at:, first:)
      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)["issue"].first).to include(
        "code" => "invalid",
        "diagnostics" => a_string_starting_with("#{reference} is also written by Bundle.entry[#{first}]"),
        "expression" => ["Bundle.entry[#{at}]"]
      )
    end

    let!(:id) { create_patient }
    let(:criteria) { "Patient?identifier=http://example.org/mrn|dup-1" }

    it "fails for two entries naming it, whatever the methods, and applies neither" do
      writes = {
        "PUT" => entry("PUT", "Patient/#{id}", patient("dup-1", gender: "female")),
        "PATCH" => patch_entry(id),
        "DELETE" => entry("DELETE", "Patient/#{id}")
      }

      writes.values.repeated_permutation(2) do |pair|
        submit(*pair)
        expect_repeat("Patient/#{id}", at: 1, first: 0)
      end
      expect(Patient.find(id)).to have_attributes(version_id: 1, deleted: false)
    end

    it "fails when a conditional update or delete selects a resource another entry names" do
      named = entry("PUT", "Patient/#{id}", patient("dup-1", gender: "female"))

      submit(named, entry("PUT", criteria, patient("dup-1")))
      expect_repeat("Patient/#{id}", at: 1, first: 0)

      submit(named, entry("DELETE", criteria))
      expect_repeat("Patient/#{id}", at: 1, first: 0)

      expect(Patient.find(id)).to have_attributes(version_id: 1, deleted: false)
    end

    it "fails when two conditional updates select the same resource" do
      submit(entry("PUT", criteria, patient("dup-1")), entry("PUT", "Patient?_id=#{id}", patient("dup-1")))

      expect_repeat("Patient/#{id}", at: 1, first: 0)
      expect(Patient.find(id).version_id).to eq(1)
    end

    it "fails when a conditional entry selects what the same transaction created" do
      new_criteria = "identifier=http://example.org/mrn|dup-2"
      create = entry("POST", "Patient", patient("dup-2"), ifNoneExist: new_criteria)

      submit(create, create)
      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)["issue"].first["expression"]).to eq(["Bundle.entry[1]"])

      submit(create, entry("PUT", "Patient?#{new_criteria}", patient("dup-2")))
      expect(response).to have_http_status(:bad_request)
      expect(Patient.count).to eq(1)
    end

    it "allows reading it, and a conditional create that found it, next to the one write" do
      submit(
        entry("GET", "Patient/#{id}"), entry("GET", "Patient/#{id}"),
        entry("POST", "Patient", patient("dup-1"), ifNoneExist: criteria.delete_prefix("Patient?")),
        entry("PUT", "Patient/#{id}", patient("dup-1", gender: "female"))
      )

      expect(response).to have_http_status(:ok)
      expect(Patient.find(id).version_id).to eq(2)
    end

    it "allows the same id under two types" do
      Organization.create!(id: id, version_id: 1, last_updated: Time.current, content: valid_organization_payload)

      submit(
        entry("PUT", "Patient/#{id}", patient("dup-1")), entry("PUT", "Organization/#{id}", valid_organization_payload)
      )

      expect(response).to have_http_status(:ok)
    end

    it "is allowed in a batch, whose entries are independent" do
      submit(
        entry("PUT", "Patient/#{id}", patient("dup-1")), entry("PUT", "Patient/#{id}", patient("dup-1")), type: "batch"
      )

      expect(response).to have_http_status(:ok)
      expect(Patient.find(id).version_id).to eq(3)
    end
  end

  describe "entries that blow up" do
    let(:good) { { "resource" => valid_patient_payload, "request" => { "method" => "POST", "url" => "Patient" } } }
    let(:bad) { { "resource" => valid_patient_payload.merge("name" => "abc"), "request" => { "method" => "POST", "url" => "Patient" } } }

    def statuses
      JSON.parse(response.body)["entry"].map { |entry| entry["response"]["status"].to_i }
    end

    it "fails only that entry of a batch, and reports the others" do
      post "/", params: { "resourceType" => "Bundle", "type" => "batch", "entry" => [
        good, bad, "not an object", { "request" => "nor this" },
        { "request" => { "method" => "GET", "url" => "Patient?identifier=%00" } }, good
      ] }, as: :json

      expect(response).to have_http_status(:ok)
      expect(statuses).to eq([201, 422, 400, 400, 500, 201])
      expect(Patient.count).to eq(2)
    end

    it "fails a transaction with a malformed entry as a client error, storing nothing" do
      post "/", params: { "resourceType" => "Bundle", "type" => "transaction", "entry" => [good, "not an object"] }, as: :json

      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)["issue"].first["expression"]).to eq(["Bundle.entry[1]"])
      expect(Patient.count).to eq(0)
    end

    it "returns 422 when entry is not an array" do
      post "/", params: { "resourceType" => "Bundle", "type" => "batch", "entry" => good }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "PATCH entries (Binary-wrapped JSON Patch)" do
    def patch_binary(operations)
      {
        "resourceType" => "Binary",
        "contentType" => "application/json-patch+json",
        "data" => Base64.strict_encode64(operations.to_json)
      }
    end

    it "applies a PATCH entry in a transaction" do
      post "/Patient", params: valid_patient_payload, as: :json
      patient_id = JSON.parse(response.body)["id"]

      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            "resource" => patch_binary([{ "op" => "replace", "path" => "/gender", "value" => "female" }]),
            "request" => { "method" => "PATCH", "url" => "Patient/#{patient_id}" }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:ok)
      entry = JSON.parse(response.body)["entry"].first
      expect(entry["response"]["status"]).to start_with("200")
      expect(entry["resource"]["gender"]).to eq("female")
      expect(entry["resource"]["meta"]["versionId"]).to eq("2")
    end

    it "rejects a PATCH entry whose resource is not a JSON Patch Binary" do
      post "/Patient", params: valid_patient_payload, as: :json
      patient_id = JSON.parse(response.body)["id"]

      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "batch",
        "entry" => [
          {
            "resource" => { "resourceType" => "Binary", "contentType" => "text/plain", "data" => "eA==" },
            "request" => { "method" => "PATCH", "url" => "Patient/#{patient_id}" }
          },
          { "request" => { "method" => "GET", "url" => "Patient/#{patient_id}" } }
        ]
      }, as: :json

      body = JSON.parse(response.body)
      expect(body["entry"][0]["response"]["status"]).to start_with("400")
      expect(body["entry"][1]["response"]["status"]).to start_with("200")

      get "/Patient/#{patient_id}"
      expect(JSON.parse(response.body)["meta"]["versionId"]).to eq("1")
    end

    it "rejects a PATCH entry whose ifMatch is stale" do
      post "/Patient", params: valid_patient_payload, as: :json
      patient_id = JSON.parse(response.body)["id"]

      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            "resource" => patch_binary([{ "op" => "replace", "path" => "/gender", "value" => "female" }]),
            "request" => { "method" => "PATCH", "url" => "Patient/#{patient_id}", "ifMatch" => 'W/"99"' }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:precondition_failed)
      get "/Patient/#{patient_id}"
      expect(JSON.parse(response.body)["meta"]["versionId"]).to eq("1")
    end

    it "applies a PATCH entry whose ifMatch matches the current version" do
      post "/Patient", params: valid_patient_payload, as: :json
      patient_id = JSON.parse(response.body)["id"]

      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            "resource" => patch_binary([{ "op" => "replace", "path" => "/gender", "value" => "female" }]),
            "request" => { "method" => "PATCH", "url" => "Patient/#{patient_id}", "ifMatch" => 'W/"1"' }
          }
        ]
      }, as: :json

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["entry"].first["resource"]["meta"]["versionId"]).to eq("2")
    end

    it "rolls back the whole transaction when a PATCH entry fails" do
      post "/Patient", params: valid_patient_payload, as: :json
      patient_id = JSON.parse(response.body)["id"]

      post "/", params: {
        "resourceType" => "Bundle",
        "type" => "transaction",
        "entry" => [
          {
            "resource" => valid_patient_payload,
            "request" => { "method" => "POST", "url" => "Patient" }
          },
          {
            "resource" => patch_binary([{ "op" => "test", "path" => "/gender", "value" => "female" }]),
            "request" => { "method" => "PATCH", "url" => "Patient/#{patient_id}" }
          }
        ]
      }, as: :json

      expect(response).not_to have_http_status(:ok)
      expect(Patient.where(deleted: false).count).to eq(1) # the POST was rolled back
    end
  end

  describe "entry-point validation" do
    it "returns 400 when resourceType is not Bundle" do
      post "/", params: { "resourceType" => "Patient" }, as: :json

      expect(response).to have_http_status(:bad_request)
    end

    it "returns 400 for malformed JSON" do
      post "/", params: "{not valid json", headers: { "CONTENT_TYPE" => "application/fhir+json" }

      expect(response).to have_http_status(:bad_request)
    end
  end
end
