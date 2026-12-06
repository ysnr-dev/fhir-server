module Fhir
  module ExtractionDefinitions
    module Device
      # deviceName is 0..* backbone elements each carrying a `name`; they are
      # flattened into one space-joined column so the "device-name" search can
      # match any of them (the same shape as Patient.name_text).
      # udiCarrier is 0..*, but one Device record stands for one physical unit and
      # carries one UDI, so only the first carrier's DI is indexed (udi-di).
      # lotNumber / serialNumber back the local lot-number / serial-number searches
      # used to find the patients who received a recalled lot.
      FIELDS = {
        status: { path: "status" },
        type_code: { path: "type", transform: :coding_code },
        patient_reference: { path: "patient.reference" },
        owner_reference: { path: "owner.reference" },
        location_reference: { path: "location.reference" },
        manufacturer: { path: "manufacturer" },
        model_number: { path: "modelNumber" },
        device_name_text: { path: "deviceName", transform: :name_list_text },
        url: { path: "url" },
        udi_di: { path: "udiCarrier", transform: :first_element_value, with: "deviceIdentifier" },
        lot_number: { path: "lotNumber" },
        serial_number: { path: "serialNumber" }
      }.freeze

      TOKENS = {
        "status" => { path: "status", kind: :code },
        "type"   => { path: "type", kind: :codeable_concept }
      }.freeze
    end
  end
end
