require "rails_helper"

# 参照・履歴まわりの検索の追加分(fhir-client の上流要望 C-17〜C-30)。
RSpec.describe "Reference, boolean and history search additions", type: :request do
  let(:strict) { { "Prefer" => "handling=strict" } }
  let(:patient_id) { create_resource("Patient", valid_patient_payload) }

  def create_resource(type, payload)
    post "/#{type}", params: payload, as: :json
    expect(response).to have_http_status(:created), response.body
    JSON.parse(response.body)["id"]
  end

  def entries(path, params)
    get path, params: params, headers: strict
    expect(response).to have_http_status(:ok), response.body
    JSON.parse(response.body)["entry"].to_a
  end

  def ids(path, params)
    entries(path, params).map { |entry| entry["resource"]["id"] }
  end

  def typed_ids(path, params)
    entries(path, params).map { |entry| "#{entry['resource']['resourceType']}/#{entry['resource']['id']}" }
  end

  describe "Procedure focal-device" do
    let(:device_id) { create_resource("Device", valid_device_payload(patient_id: patient_id)) }
    let(:other_device_id) { create_resource("Device", valid_device_payload(patient_id: patient_id)) }
    let!(:insertion) do
      create_resource("Procedure", valid_procedure_payload(subject_id: patient_id).merge(
        "focalDevice" => [{ "manipulated" => { "reference" => "Device/#{device_id}" } }]
      ))
    end
    let!(:plain) { create_resource("Procedure", valid_procedure_payload(subject_id: patient_id)) }

    it "finds the procedure by the device it manipulated" do
      expect(ids("/Procedure", "focal-device" => "Device/#{device_id}")).to eq([insertion])
      expect(ids("/Procedure", "focal-device" => device_id)).to eq([insertion])
      expect(ids("/Procedure", "focal-device" => "Device/#{other_device_id}")).to eq([])
      expect(ids("/Procedure", "focal-device:missing" => "true")).to eq([plain])
    end

    it "resolves _include and _revinclude" do
      expect(typed_ids("/Procedure", "_id" => insertion, "_include" => "Procedure:focal-device"))
        .to contain_exactly("Procedure/#{insertion}", "Device/#{device_id}")
      expect(typed_ids("/Device", "_id" => device_id, "_revinclude" => "Procedure:focal-device"))
        .to contain_exactly("Device/#{device_id}", "Procedure/#{insertion}")
    end
  end

  describe "Observation device / focus / performer" do
    let(:device_id) { create_resource("Device", valid_device_payload(patient_id: patient_id)) }
    let(:practitioner_id) { create_resource("Practitioner", valid_practitioner_payload) }
    let!(:check) do
      create_resource("Observation", valid_observation_payload(subject_id: patient_id).merge(
        "device" => { "reference" => "Device/#{device_id}" },
        "focus" => [{ "reference" => "Device/#{device_id}" }],
        "performer" => [{ "reference" => "Practitioner/#{practitioner_id}" }]
      ))
    end
    let!(:plain) { create_resource("Observation", valid_observation_payload(subject_id: patient_id)) }

    it "finds by the 0..1 device object" do
      expect(ids("/Observation", "device" => "Device/#{device_id}")).to eq([check])
      expect(ids("/Observation", "device" => "Device/none")).to eq([])
      expect(ids("/Observation", "device:missing" => "true")).to eq([plain])
      expect(ids("/Observation", "device:missing" => "false")).to eq([check])
    end

    it "finds by focus and performer" do
      expect(ids("/Observation", "focus" => "Device/#{device_id}")).to eq([check])
      expect(ids("/Observation", "performer" => practitioner_id)).to eq([check])
      expect(ids("/Observation", "performer" => "Practitioner/none")).to eq([])
    end

    it "reaches the observations from the device with _revinclude and _has" do
      expect(typed_ids("/Device", "_id" => device_id, "_revinclude" => "Observation:device"))
        .to contain_exactly("Device/#{device_id}", "Observation/#{check}")
      expect(typed_ids("/Device", "_id" => device_id, "_revinclude" => "Observation:focus"))
        .to contain_exactly("Device/#{device_id}", "Observation/#{check}")
      expect(ids("/Device", "_has:Observation:device:status" => "final")).to eq([device_id])
      expect(ids("/Device", "_has:Observation:device:status" => "cancelled")).to eq([])
    end
  end

  describe "Provenance:target on a Device" do
    it "is reachable with _revinclude" do
      device_id = create_resource("Device", valid_device_payload(patient_id: patient_id))
      practitioner_id = create_resource("Practitioner", valid_practitioner_payload)
      provenance_id = create_resource(
        "Provenance", valid_provenance_payload(target_reference: "Device/#{device_id}", author_id: practitioner_id)
      )

      expect(typed_ids("/Device", "_id" => device_id, "_revinclude" => "Provenance:target"))
        .to contain_exactly("Device/#{device_id}", "Provenance/#{provenance_id}")
    end
  end

  describe "Composition entry / event-detail" do
    let(:condition_id) { create_resource("Condition", valid_condition_payload(subject_id: patient_id)) }
    let(:request_id) { create_resource("ServiceRequest", valid_service_request_payload(subject_id: patient_id)) }
    let!(:summary) do
      payload = valid_composition_payload(subject_id: patient_id)
      payload["section"] = [
        payload["section"].first.merge("entry" => [{ "reference" => "Condition/#{condition_id}" }])
      ]
      payload["event"] = [{ "detail" => [{ "reference" => "ServiceRequest/#{request_id}" }] }]
      create_resource("Composition", payload)
    end
    let!(:plain) { create_resource("Composition", valid_composition_payload(subject_id: patient_id)) }

    it "includes the records a section lists" do
      expect(typed_ids("/Composition", "_id" => summary, "_include" => "Composition:entry"))
        .to contain_exactly("Composition/#{summary}", "Condition/#{condition_id}")
    end

    it "finds and reverse-includes by event.detail" do
      expect(ids("/Composition", "event-detail" => "ServiceRequest/#{request_id}")).to eq([summary])
      expect(ids("/Composition", "event-detail" => request_id)).to eq([summary])
      expect(ids("/Composition", "event-detail" => "ServiceRequest/none")).to eq([])
      expect(typed_ids("/ServiceRequest", "_id" => request_id, "_revinclude" => "Composition:event-detail"))
        .to contain_exactly("ServiceRequest/#{request_id}", "Composition/#{summary}")
    end
  end

  describe "boolean :not" do
    it "keeps true and unset" do
      active = create_resource("Patient", valid_patient_payload("active" => true))
      inactive = create_resource("Patient", valid_patient_payload("active" => false))
      unset = create_resource("Patient", valid_patient_payload.except("active"))

      expect(ids("/Patient", "active:not" => "false")).to contain_exactly(active, unset)
      expect(ids("/Patient", "active:not" => "true")).to contain_exactly(inactive, unset)
    end
  end

  describe "Task due (restriction.period.end)" do
    def create_task(due)
      payload = valid_task_payload(for_id: patient_id)
      payload["restriction"] = { "period" => { "end" => due } } if due
      create_resource("Task", payload)
    end

    let!(:overdue) { create_task("2026-11-01") }
    let!(:later) { create_task("2026-12-20") }
    let!(:open_ended) { create_task(nil) }

    it "filters, counts and sorts by the due date" do
      expect(ids("/Task", "due" => "lt2026-11-29")).to eq([overdue])
      expect(ids("/Task", "due" => "ge2026-11-29")).to eq([later])
      expect(ids("/Task", "due:missing" => "true")).to eq([open_ended])
      expect(ids("/Task", "_sort" => "due")).to eq([overdue, later, open_ended])
      expect(ids("/Task", "_sort" => "-due")).to eq([later, overdue, open_ended])

      get "/Task", params: { "due" => "lt2026-11-29", "_summary" => "count" }, headers: strict
      expect(JSON.parse(response.body)["total"]).to eq(1)
    end

    it "does not treat a task due on the day as before that day" do
      due_today = create_task("2026-11-29")

      expect(ids("/Task", "due" => "lt2026-11-29")).to eq([overdue])
      expect(ids("/Task", "due" => "ge2026-11-29")).to contain_exactly(due_today, later)
      expect(ids("/Task", "due" => "le2026-11-29")).to contain_exactly(overdue, due_today)
    end
  end

  describe "type-level _history with _deleted=true" do
    it "returns only the versions of resources that are deleted now" do
      kept = create_resource("Observation", valid_observation_payload(subject_id: patient_id))
      gone = create_resource("Observation", valid_observation_payload(subject_id: patient_id))
      other_patient = create_resource("Patient", valid_patient_payload)
      gone_elsewhere = create_resource("Observation", valid_observation_payload(subject_id: other_patient))
      delete "/Observation/#{gone}"
      delete "/Observation/#{gone_elsewhere}"

      get "/Observation/_history", params: { "_deleted" => "true" }
      expect(response).to have_http_status(:ok), response.body
      urls = JSON.parse(response.body)["entry"].map { |entry| entry["request"]["url"] }
      expect(urls.map { |url| url.split("/")[1] }.uniq).to contain_exactly(gone, gone_elsewhere)
      expect(urls).not_to include(a_string_including(kept))

      get "/Observation/_history", params: { "_deleted" => "true", "subject" => "Patient/#{patient_id}" }
      body = JSON.parse(response.body)
      expect(body["entry"].map { |entry| entry["request"]["method"] }).to eq(%w[DELETE POST])
      expect(body["entry"].map { |entry| entry["request"]["url"].split("/")[1] }.uniq).to eq([gone])

      get "/Observation/_history", params: { "subject" => "Patient/#{patient_id}" }
      expect(JSON.parse(response.body)["total"]).to eq(3)
    end
  end

  describe "chains and _has over 0..* references" do
    def create_order(category)
      create_resource("ServiceRequest", valid_service_request_payload(subject_id: patient_id).merge(
        "category" => [{ "coding" => [{ "system" => "http://example.org/order-type", "code" => category }] }]
      ))
    end

    def create_line(order_id)
      create_resource("MedicationRequest", valid_medication_request_payload(subject_id: patient_id).merge(
        "basedOn" => [{ "reference" => "ServiceRequest/#{order_id}" }]
      ))
    end

    it "gives the same answer through containment and through the SQL join" do
      prescription = create_order("prescription")
      injection = create_order("injection")
      rx_line = create_line(prescription)
      create_line(injection)
      orphan = create_resource("MedicationRequest", valid_medication_request_payload(subject_id: patient_id))

      chain = { "based-on.category" => "http://example.org/order-type|prescription" }
      expect(ids("/MedicationRequest", chain)).to eq([rx_line])

      stub_const("Fhir::Search::CHAIN_CONTAINMENT_LIMIT", 0)
      expect(ids("/MedicationRequest", chain)).to eq([rx_line])
      expect(ids("/MedicationRequest", "based-on.category" => "http://example.org/order-type|none")).to eq([])
      expect(ids("/MedicationRequest", "based-on:missing" => "true")).to eq([orphan])
    end

    it "resolves _has over a 0..* reference in SQL" do
      prescription = create_order("prescription")
      create_order("injection")
      create_line(prescription)

      expect(ids("/ServiceRequest", "_has:MedicationRequest:based-on:status" => "active")).to eq([prescription])
      expect(ids("/ServiceRequest", "_has:MedicationRequest:based-on:status" => "stopped")).to eq([])
    end
  end
end
