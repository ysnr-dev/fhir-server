module Fhir
  module FhirPath
    # Type names and the `is` / `as` / `ofType` test.
    #
    # JSON carries no type information, so the type of a value is known for
    # certain only in a few cases: a choice element reached through its base
    # name (`value` -> `valueQuantity` says Quantity), a resource (it has
    # `resourceType`), and what the JSON shape rules out (a JSON string is not
    # a Quantity; `true` is a boolean). Every other question -- "is this JSON
    # string a uri or a code?" -- raises Unsupported.
    module Types
      PRIMITIVES = %w[
        base64Binary boolean canonical code date dateTime decimal id instant integer markdown oid
        positiveInt string time unsignedInt uri url uuid
      ].freeze
      # The R4 "open type" list (the types allowed for value[x]). Verified
      # against the R4 core package: no choice element uses a type outside
      # PRIMITIVES + COMPLEX.
      COMPLEX = %w[
        Address Age Annotation Attachment CodeableConcept Coding ContactPoint Count Distance Duration
        HumanName Identifier Money Period Quantity Range Ratio Reference SampledData Signature Timing
        ContactDetail Contributor DataRequirement Expression ParameterDefinition RelatedArtifact
        TriggerDefinition UsageContext Dosage Meta
      ].freeze
      # Complex types that never appear as a choice suffix but are legal type
      # names in an expression.
      OTHER_COMPLEX = %w[Extension Narrative ElementDefinition].freeze
      # "valueQuantity" = "value" + "Quantity": suffix (capitalized) -> type.
      CHOICE_SUFFIXES = (PRIMITIVES + COMPLEX).to_h { |type| [type[0].upcase + type[1..], type] }.freeze

      # R4 elements that are NOT choices although their name is
      # <sibling element name> + <type name> (DiagnosticReport.conclusion vs
      # .conclusionCode, Coverage.subscriber vs .subscriberId, ...). Without
      # this list `conclusion.exists()` would be answered from
      # `conclusionCode` when `conclusion` is absent. Extracted from the R4
      # core package: every non-choice element whose name collides this way
      # with a sibling; none of these names is a real choice key elsewhere.
      NON_CHOICE_KEYS = %w[
        formCode dataPeriod typeReference paymentDate reasonCode reasonReference subscriberId
        languageCode conclusionCode preAuthRefPeriod statusDate instantiatesCanonical instantiatesUri
        sourceId sequenceAttachment nTerminalModificationId cTerminalModificationId organismId
        responseCode
      ].to_set.freeze

      RESOURCES = %w[
        Account ActivityDefinition AdverseEvent AllergyIntolerance Appointment AppointmentResponse AuditEvent
        Basic Binary BiologicallyDerivedProduct BodyStructure Bundle CapabilityStatement CarePlan
        CareTeam CatalogEntry ChargeItem ChargeItemDefinition Claim ClaimResponse ClinicalImpression
        CodeSystem Communication CommunicationRequest CompartmentDefinition Composition ConceptMap Condition
        Consent Contract Coverage CoverageEligibilityRequest CoverageEligibilityResponse DetectedIssue Device
        DeviceDefinition DeviceMetric DeviceRequest DeviceUseStatement DiagnosticReport DocumentManifest
        DocumentReference EffectEvidenceSynthesis Encounter Endpoint EnrollmentRequest EnrollmentResponse
        EpisodeOfCare EventDefinition Evidence EvidenceVariable ExampleScenario ExplanationOfBenefit
        FamilyMemberHistory Flag Goal GraphDefinition Group GuidanceResponse HealthcareService ImagingStudy
        Immunization ImmunizationEvaluation ImmunizationRecommendation ImplementationGuide InsurancePlan
        Invoice Library Linkage List Location Measure MeasureReport Media Medication MedicationAdministration
        MedicationDispense MedicationKnowledge MedicationRequest MedicationStatement MedicinalProduct
        MedicinalProductAuthorization MedicinalProductContraindication MedicinalProductIndication
        MedicinalProductIngredient MedicinalProductInteraction MedicinalProductManufactured
        MedicinalProductPackaged MedicinalProductPharmaceutical MedicinalProductUndesirableEffect
        MessageDefinition MessageHeader MolecularSequence NamingSystem NutritionOrder Observation
        ObservationDefinition OperationDefinition OperationOutcome Organization OrganizationAffiliation
        Parameters Patient PaymentNotice PaymentReconciliation Person PlanDefinition Practitioner
        PractitionerRole Procedure Provenance Questionnaire QuestionnaireResponse RelatedPerson RequestGroup
        ResearchDefinition ResearchElementDefinition ResearchStudy ResearchSubject RiskAssessment
        RiskEvidenceSynthesis Schedule SearchParameter ServiceRequest Slot Specimen SpecimenDefinition
        StructureDefinition StructureMap Subscription Substance SubstanceNucleicAcid SubstancePolymer
        SubstanceProtein SubstanceReferenceInformation SubstanceSourceMaterial SubstanceSpecification
        SupplyDelivery SupplyRequest Task TerminologyCapabilities TestReport TestScript ValueSet
        VerificationResult VisionPrescription
      ].to_set.freeze
      # Resources that derive from Resource directly, not DomainResource.
      NON_DOMAIN_RESOURCES = %w[Bundle Binary Parameters].freeze
      ABSTRACT_RESOURCES = %w[Resource DomainResource].freeze

      # Direct supertype, for the types where FHIR has one below Element.
      PARENTS = {
        "code" => "string", "id" => "string", "markdown" => "string",
        "url" => "uri", "canonical" => "uri", "oid" => "uri", "uuid" => "uri",
        "positiveInt" => "integer", "unsignedInt" => "integer",
        "Age" => "Quantity", "Count" => "Quantity", "Distance" => "Quantity", "Duration" => "Quantity"
      }.freeze

      # FHIRPath System types and the FHIR primitive each corresponds to.
      # R4 invariants mix the two freely (que-7 says `answer is Boolean` about
      # a FHIR boolean), and a strict reading would fail every resource the
      # invariant is meant to accept, so they are treated as the same type.
      SYSTEM_TYPES = {
        "Boolean" => "boolean", "String" => "string", "Integer" => "integer", "Decimal" => "decimal",
        "Date" => "date", "DateTime" => "dateTime", "Time" => "time"
      }.freeze

      # What a JSON value of each shape could be when nothing else is known.
      INTEGER_SHAPED = %w[integer positiveInt unsignedInt decimal].freeze
      STRING_SHAPED = (PRIMITIVES - %w[boolean decimal integer positiveInt unsignedInt]).freeze
      KNOWN = (PRIMITIVES + COMPLEX + OTHER_COMPLEX + ABSTRACT_RESOURCES).to_set.merge(RESOURCES).freeze

      module_function

      # Resolves a type specifier to the FHIR type name used by `match?`.
      def normalize(namespace, name)
        case namespace
        when "System"
          SYSTEM_TYPES.fetch(name) { raise Unsupported, "Type System.#{name} is not supported" }
        when "FHIR", nil
          return name if KNOWN.include?(name)
          return SYSTEM_TYPES[name] if namespace.nil? && SYSTEM_TYPES.key?(name)

          raise Unsupported, "Type #{name} is not supported"
        else
          raise Unsupported, "Type namespace #{namespace} is not supported"
        end
      end

      # true / false when certain, Unsupported otherwise.
      def match?(item, asked)
        candidates = candidates(item)
        if ABSTRACT_RESOURCES.include?(asked)
          return false unless candidates.is_a?(Array) && candidates.size == 1 && resource_hash?(item)

          return asked == "Resource" || NON_DOMAIN_RESOURCES.exclude?(candidates.first)
        end

        if candidates == :complex
          # A Hash without resourceType is some complex datatype or backbone
          # element: certainly not a primitive or a resource, but which
          # complex type cannot be told from JSON.
          return false unless COMPLEX.include?(asked) || OTHER_COMPLEX.include?(asked)

          raise Unsupported, "Cannot determine whether an element is a #{asked} without type information"
        end

        relations = candidates.map { |candidate| relation(candidate, asked) }
        return false if relations.all?(:none)
        return true if relations.all?(:same)

        # Either the shape leaves several types open, or the value is a
        # subtype of the asked type (engines disagree on whether e.g.
        # `ofType(string)` selects a code).
        raise Unsupported, "Cannot determine whether a value is a #{asked} without type information"
      end

      def candidates(item)
        return system_candidates(item) unless item.is_a?(Node)
        return [item.type] if item.type

        case item.value
        when Hash then resource_hash?(item) ? [item.value["resourceType"]] : :complex
        when true, false then ["boolean"]
        when Integer then INTEGER_SHAPED
        when Numeric then ["decimal"]
        when String then STRING_SHAPED
        else PRIMITIVES
        end
      end

      def system_candidates(value)
        case value
        when String then ["string"]
        when true, false then ["boolean"]
        when Integer then ["integer"]
        when Numeric then ["decimal"]
        when Temporal then [value.type_name]
        else raise Unsupported, "Unknown value type #{value.class}"
        end
      end

      def resource_hash?(item)
        item.is_a?(Node) && item.type.nil? && item.value.is_a?(Hash) && item.value["resourceType"].is_a?(String)
      end

      def relation(candidate, asked)
        return :same if candidate == asked
        return :sub if PARENTS[candidate] == asked

        :none
      end
    end
  end
end
