module Fhir
  # Allow-list of the reference search parameters that `_include` / `_revinclude`
  # may traverse, keyed by "SourceType" then search parameter name. Only the
  # entries listed here are honored; anything else is ignored (per the FHIR spec,
  # a server may silently drop unsupported include parameters).
  #
  # Each definition describes how to read the reference out of the source's FHIR
  # `content`. Single-valued (0..1) and multi-valued (0..*) references use
  # different keys:
  #   targets   - resource types the reference is allowed to point at
  #   alias     - name of another param in the same source whose definition to use
  #
  #   single-valued:
  #     path    - keys to dig the reference string ("Type/id") out of `content`
  #     column  - extracted search column, used for indexed reverse lookups
  #
  #   multi-valued (multiple: true):
  #     jsonb_key - the `content` array key holding the repeating element
  #     ref_path  - keys from each array element down to the reference string;
  #                 used both to read refs (forward) and to build the jsonb
  #                 containment query (reverse), GIN-indexed on `content`
  module SearchReferences
    MAP = {
      "Encounter" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "service-provider" => { path: %w[serviceProvider reference], targets: %w[Organization], column: "service_provider_reference" },
        "location" => { multiple: true, jsonb_key: "location", ref_path: %w[location reference], targets: %w[Location] },
        "participant" => { multiple: true, jsonb_key: "participant", ref_path: %w[individual reference], targets: %w[Practitioner PractitionerRole] },
        "practitioner" => { alias: "participant" },
        # 受診を生んだ予約。予約の検索に _revinclude=Encounter:appointment を添えると
        # 「その予約が受診(受付)まで進んだか」が 1 リクエストで引ける。
        "appointment" => { multiple: true, jsonb_key: "appointment", ref_path: %w[reference], targets: %w[Appointment] }
      },
      "MedicationRequest" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        "requester" => { path: %w[requester reference], targets: %w[Practitioner PractitionerRole Organization], column: "requester_reference" },
        "based-on" => { multiple: true, jsonb_key: "basedOn", ref_path: %w[reference], targets: %w[ServiceRequest] }
      },
      "Medication" => {
        "manufacturer" => { path: %w[manufacturer reference], targets: %w[Organization], column: "manufacturer_reference" }
      },
      "MedicationDispense" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "context" => { path: %w[context reference], targets: %w[Encounter], column: "context_reference" },
        "prescription" => { multiple: true, jsonb_key: "authorizingPrescription", ref_path: %w[reference], targets: %w[MedicationRequest] },
        # 出庫記録(Procedure)に伴う払出(輸血の製剤バッグ)。出庫記録を含む検索に
        # _revinclude:iterate=MedicationDispense:part-of を添えると、払い出したバッグまで
        # 同じ応答で揃う。
        "part-of" => { multiple: true, jsonb_key: "partOf", ref_path: %w[reference], targets: %w[Procedure] }
      },
      "MedicationAdministration" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "context" => { path: %w[context reference], targets: %w[Encounter], column: "context_reference" },
        "request" => { path: %w[request reference], targets: %w[MedicationRequest], column: "request_reference" },
        # 実施記録(Procedure)に伴う投与(放射線検査の造影剤)。実施記録を含む検索に
        # _revinclude:iterate=MedicationAdministration:part-of を添えると、使った薬剤まで
        # 同じ応答で揃う。
        "part-of" => { multiple: true, jsonb_key: "partOf", ref_path: %w[reference], targets: %w[Procedure] }
      },
      "MedicationStatement" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "context" => { path: %w[context reference], targets: %w[Encounter], column: "context_reference" }
      },
      "Observation" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        # 実施記録に伴って測った値(放射線検査の被曝線量)。
        "part-of" => { multiple: true, jsonb_key: "partOf", ref_path: %w[reference], targets: %w[Procedure] },
        # 測定の元になった依頼・計画。指示の検索に _revinclude=Observation:based-on を添えると
        # 観察項目の実施記録が、評価の検索に _include=Observation:based-on を添えると評価した
        # 計画が同じ応答で揃う。
        "based-on" => { multiple: true, jsonb_key: "basedOn", ref_path: %w[reference],
                         targets: %w[ServiceRequest CarePlan] },
        # 抽出元のテンプレート回答。回答の検索に
        # _revinclude=Observation:derived-from を添えると、その回答から作られた値まで
        # 同じ応答で揃う。
        "derived-from" => { multiple: true, jsonb_key: "derivedFrom", ref_path: %w[reference],
                             targets: %w[QuestionnaireResponse] },
        "performer" => { multiple: true, jsonb_key: "performer", ref_path: %w[reference],
                          targets: %w[Practitioner PractitionerRole Organization] },
        # 機器を指す記録(点検など)。機器の検索に _revinclude=Observation:device /
        # Observation:focus を添えると、その機器についての記録が同じ応答で揃う。
        "device" => { multiple: true, object: true, jsonb_key: "device", ref_path: %w[reference],
                       targets: %w[Device] },
        "focus" => { multiple: true, jsonb_key: "focus", ref_path: %w[reference],
                      targets: %w[Device Procedure] }
      },
      "Specimen" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        # 採取の元になったオーダー。オーダーの検索に _revinclude=Specimen:request を
        # 添えると「そのオーダーの管(検体)がどこまで揃ったか」が 1 リクエストで引ける。
        "request" => { multiple: true, jsonb_key: "request", ref_path: %w[reference],
                        targets: %w[ServiceRequest] }
      },
      "ImagingStudy" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" }
      },
      "DiagnosticReport" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        "result" => { multiple: true, jsonb_key: "result", ref_path: %w[reference], targets: %w[Observation] },
        "specimen" => { multiple: true, jsonb_key: "specimen", ref_path: %w[reference], targets: %w[Specimen] },
        # 結果の元になったオーダー(検体検査オーダーのヘッダ)。オーダーの検索に
        # _revinclude=DiagnosticReport:based-on を添えると「そのオーダーに結果が
        # 付いているか」を 1 リクエストで判定できる。
        "based-on" => { multiple: true, jsonb_key: "basedOn", ref_path: %w[reference], targets: %w[ServiceRequest] }
      },
      "ServiceRequest" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        "requester" => { path: %w[requester reference], targets: %w[Practitioner PractitionerRole Organization], column: "requester_reference" },
        # 依頼先(他科依頼の依頼先診療科・宛先の医師)。他科依頼一覧に
        # _include=ServiceRequest:performer を添えると依頼先の名称まで同じ応答で揃う。
        "performer" => { multiple: true, jsonb_key: "performer", ref_path: %w[reference],
                         targets: %w[Organization Practitioner PractitionerRole CareTeam] },
        # ServiceRequest が別の ServiceRequest にぶら下がる形(オーダーのヘッダと明細)。
        # 親から子を引く _revinclude=ServiceRequest:based-on と、:iterate による
        # 2 段目(パネルの構成項目)の展開に使う。
        "based-on" => { multiple: true, jsonb_key: "basedOn", ref_path: %w[reference], targets: %w[ServiceRequest] },
        # 依頼の理由(対象の病名)。オーダーの検索に _include=ServiceRequest:reason-reference を
        # 添えると、絞り込んだプロブレムの Condition まで同じ応答で揃う。
        "reason-reference" => { multiple: true, jsonb_key: "reasonReference", ref_path: %w[reference],
                                 targets: %w[Condition] }
      },
      "Task" => {
        # Task.for の検索パラメータ名は FHIR 上 "subject"。patient はその別名。
        "subject" => { path: %w[for reference], targets: %w[Patient], column: "for_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        "requester" => { path: %w[requester reference], column: "requester_reference",
                          targets: %w[Practitioner PractitionerRole Organization Patient Device RelatedPerson] },
        "owner" => { path: %w[owner reference], column: "owner_reference",
                      targets: %w[Practitioner PractitionerRole Organization Patient Device RelatedPerson CareTeam] },
        # focus は作業対象そのもの、based-on は作業を生んだ依頼。オーダー画面は
        # _revinclude=Task:based-on で「そのオーダーが今どこまで進んだか」を引く。
        # focus は進捗(ServiceRequest)のほか、通知の対象(検査結果・来歴の承認待ち・入院・
        # 記録の確認待ち・測定値)も指すので、記録から通知を逆引きできるよう記録の型を並べる。
        "focus" => { path: %w[focus reference], column: "focus_reference",
                     targets: %w[ServiceRequest MedicationRequest Provenance DiagnosticReport Observation
                                 Composition QuestionnaireResponse Encounter Procedure
                                 MedicationAdministration Condition Specimen AllergyIntolerance
                                 Appointment Flag CarePlan Goal Task] },
        "based-on" => { multiple: true, jsonb_key: "basedOn", ref_path: %w[reference], targets: %w[ServiceRequest] },
        "part-of" => { multiple: true, jsonb_key: "partOf", ref_path: %w[reference], targets: %w[Task] }
      },
      # オーダー画面は _revinclude=Provenance:target で「このオーダーを誰が代行入力し、
      # 誰が承認したか」を本体と一緒に引く。targets に挙げた型だけが逆引きの対象になる
      # (挙げ忘れると静かに 0 件になるので、来歴を残したい型はここに足す)。
      "Provenance" => {
        "target" => { multiple: true, jsonb_key: "target", ref_path: %w[reference],
                       targets: %w[ServiceRequest MedicationRequest Task Procedure
                                   MedicationAdministration Observation Condition Composition
                                   QuestionnaireResponse DiagnosticReport Specimen Encounter
                                   AllergyIntolerance Appointment Patient Flag CarePlan Goal Device
                                   Immunization] },
        "patient" => { multiple: true, jsonb_key: "target", ref_path: %w[reference], targets: %w[Patient] },
        "agent" => { multiple: true, jsonb_key: "agent", ref_path: %w[who reference],
                      targets: %w[Practitioner PractitionerRole Organization Device RelatedPerson Patient] }
      },
      # 予約画面は Appointment を起点に「誰の・どの枠・何の依頼か」を 1 リクエストで
      # 揃えたい。participant[].actor は 1 つの配列に患者も担当医も診察室も並ぶので、
      # patient / actor / location は同じ jsonb_key を参照先の型で切り分けている。
      "Appointment" => {
        # Appointment.patient は participant[].actor のうち Patient を指すもの。
        # 検索側(SearchDefinitions)は平坦化した patient_reference 列を使うが、
        # _include/_revinclude は content を辿るので配列側の定義になる。
        "patient" => { multiple: true, jsonb_key: "participant", ref_path: %w[actor reference],
                        targets: %w[Patient] },
        "actor" => { multiple: true, jsonb_key: "participant", ref_path: %w[actor reference],
                      targets: %w[Patient Practitioner PractitionerRole RelatedPerson Device Location] },
        "practitioner" => { alias: "actor" },
        "location" => { multiple: true, jsonb_key: "participant", ref_path: %w[actor reference],
                         targets: %w[Location] },
        # 枠側から予約を引く _revinclude=Appointment:slot が、空き枠一覧に
        # 「誰の予約で埋まっているか」を添えるのに使う。
        "slot" => { multiple: true, jsonb_key: "slot", ref_path: %w[reference], targets: %w[Slot] },
        "based-on" => { multiple: true, jsonb_key: "basedOn", ref_path: %w[reference],
                         targets: %w[ServiceRequest] },
        "reason-reference" => { multiple: true, jsonb_key: "reasonReference", ref_path: %w[reference],
                                 targets: %w[Condition] }
      },
      "Slot" => {
        # Slot.schedule は 1..1。枠表から枠を引く _revinclude=Slot:schedule と、
        # 枠から枠表を引く _include=Slot:schedule の両方に使う。
        "schedule" => { path: %w[schedule reference], targets: %w[Schedule], column: "schedule_reference" }
      },
      "Schedule" => {
        "actor" => { multiple: true, jsonb_key: "actor", ref_path: %w[reference],
                      targets: %w[Patient Practitioner PractitionerRole RelatedPerson Device Location] }
      },
      "PractitionerRole" => {
        "practitioner" =>{ path: %w[practitioner reference], targets: %w[Practitioner], column: "practitioner_reference" },
        "organization" => { path: %w[organization reference], targets: %w[Organization], column: "organization_reference" }
      },
      "Location" => {
        "organization" => { path: %w[managingOrganization reference], targets: %w[Organization], column: "organization_reference" },
        "partof" => { path: %w[partOf reference], targets: %w[Location], column: "partof_reference" }
      },
      "Organization" => {
        "partof" => { path: %w[partOf reference], targets: %w[Organization], column: "partof_reference" }
      },
      "Condition" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" }
      },
      "AllergyIntolerance" => {
        "patient" => { path: %w[patient reference], targets: %w[Patient], column: "patient_reference" }
      },
      "FamilyMemberHistory" => {
        "patient" => { path: %w[patient reference], targets: %w[Patient], column: "patient_reference" }
      },
      "Flag" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        "author" => { path: %w[author reference],
                       targets: %w[Practitioner PractitionerRole Organization Patient Device],
                       column: "author_reference" }
      },
      "CareTeam" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        # 構成員。チームの一覧に _include=CareTeam:participant を添えると氏名まで同じ応答で揃う。
        "participant" => { multiple: true, jsonb_key: "participant", ref_path: %w[member reference],
                           targets: %w[Practitioner PractitionerRole Organization Patient RelatedPerson CareTeam] },
        "managing-organization" => { multiple: true, jsonb_key: "managingOrganization", ref_path: %w[reference],
                                     targets: %w[Organization] }
      },
      "CarePlan" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        # 計画の入れ子(クリニカルパスの適用 → 病日 → OAT ユニット → 観察項目)。
        # 子孫は祖先すべてを partOf に並べるので、適用を指す 1 回の検索で木全体が引ける。
        "part-of" => { multiple: true, jsonb_key: "partOf", ref_path: %w[reference], targets: %w[CarePlan] },
        # 計画の達成目標。計画の検索に _include=CarePlan:goal を添えると、目標と
        # その評価まで同じ応答で揃う(Goal から計画への逆参照は R4 に無い)。
        "goal" => { multiple: true, jsonb_key: "goal", ref_path: %w[reference], targets: %w[Goal] },
        # 計画が扱う問題。看護計画の検索に _include=CarePlan:condition を添えると看護問題も揃う。
        "condition" => { multiple: true, jsonb_key: "addresses", ref_path: %w[reference], targets: %w[Condition] }
      },
      "Goal" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" }
      },
      "Procedure" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        # 実施の元になった依頼。オーダーの検索に _revinclude=Procedure:based-on を
        # 添えると「そのオーダーが実施済みか、何を使ったか」を 1 リクエストで引ける。
        # 2 件目以降の手技(partOf でぶら下がる子)も basedOn を持つので同時に付いてくる。
        # クリニカルパスのタスクは依頼を経ずに計画から直に実施されるので CarePlan も指す。
        "based-on" => { multiple: true, jsonb_key: "basedOn", ref_path: %w[reference],
                         targets: %w[ServiceRequest CarePlan] },
        "part-of" => { multiple: true, jsonb_key: "partOf", ref_path: %w[reference], targets: %w[Procedure] },
        # 手技が扱った機器(留置した管)。_include で機器の中身が、機器の検索に
        # _revinclude=Procedure:focal-device を添えると「それを入れた手技」が揃う
        # (ロット・製品からの逆引き)。
        "focal-device" => { multiple: true, jsonb_key: "focalDevice", ref_path: %w[manipulated reference],
                             targets: %w[Device] }
      },
      "Immunization" => {
        "patient" => { path: %w[patient reference], targets: %w[Patient], column: "patient_reference" }
      },
      "Coverage" => {
        "beneficiary" => { path: %w[beneficiary reference], targets: %w[Patient], column: "beneficiary_reference" },
        "patient" => { alias: "beneficiary" },
        "payor" => { multiple: true, jsonb_key: "payor", ref_path: %w[reference], targets: %w[Organization] }
      },
      "DocumentReference" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" }
      },
      "Composition" => {
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        "author" => { multiple: true, jsonb_key: "author", ref_path: %w[reference],
                       targets: %w[Practitioner PractitionerRole Organization Device Patient RelatedPerson] },
        # section[].entry[] が指す記録。退院時サマリーの検索に _include=Composition:entry を
        # 添えると、サマリーが挙げた病名などが同じ応答で揃う。
        "entry" => { multiple: true, jsonb_key: "section", nested_path: %w[entry], ref_path: %w[reference],
                      targets: %w[Condition Observation Procedure AllergyIntolerance MedicationRequest
                                  MedicationStatement DiagnosticReport ServiceRequest CarePlan Goal] },
        # event[].detail[] が指す行為。依頼の検索に _revinclude=Composition:event-detail を
        # 添えると、その依頼に応えた記録(回診記録)が揃う。
        "event-detail" => { multiple: true, jsonb_key: "event", nested_path: %w[detail], ref_path: %w[reference],
                             targets: %w[ServiceRequest] }
      },
      # Questionnaire has no Reference elements, so it has no entry here.
      # QuestionnaireResponse.questionnaire is a canonical URL ("url" or
      # "url|version"), not a { "reference": "Type/id" } object, so it cannot be
      # traversed like the others; the canonical: definition below resolves it by
      # matching Questionnaire url (+ version) instead. Forward _include only --
      # _revinclude has no meaningful reverse form and is ignored.
      "QuestionnaireResponse" => {
        "questionnaire" => { canonical: true, path: %w[questionnaire], target: "Questionnaire",
                              url_column: :url, version_column: :version },
        "subject" => { path: %w[subject reference], targets: %w[Patient], column: "subject_reference" },
        "patient" => { alias: "subject" },
        "encounter" => { path: %w[encounter reference], targets: %w[Encounter], column: "encounter_reference" },
        "author" => { path: %w[author reference], targets: %w[Practitioner], column: "author_reference" },
        "source" => { path: %w[source reference], column: "source_reference",
                       targets: %w[Patient Practitioner PractitionerRole RelatedPerson] },
        "based-on" => { multiple: true, jsonb_key: "basedOn", ref_path: %w[reference],
                         targets: %w[CarePlan ServiceRequest] },
        "part-of" => { multiple: true, jsonb_key: "partOf", ref_path: %w[reference],
                        targets: %w[Observation Procedure] }
      },
      "Device" => {
        "patient" => { path: %w[patient reference], targets: %w[Patient], column: "patient_reference" },
        # FHIR names the search param after the target, not the element (Device.owner).
        "organization" => { path: %w[owner reference], targets: %w[Organization], column: "owner_reference" },
        "location" => { path: %w[location reference], targets: %w[Location], column: "location_reference" }
      },
      "RelatedPerson" => {
        "patient" => { path: %w[patient reference], targets: %w[Patient], column: "patient_reference" }
      },
      "Group" => {
        "managing-entity" => { path: %w[managingEntity reference], column: "managing_entity_reference",
                                targets: %w[Organization Practitioner PractitionerRole RelatedPerson] },
        # Group.member is 0..* and its reference sits one level below the array
        # element (member[].entity.reference), like Encounter:location.
        "member" => { multiple: true, jsonb_key: "member", ref_path: %w[entity reference],
                       targets: %w[Patient Practitioner PractitionerRole Device] }
      }
    }.freeze

    module_function

    # Parses an `_include`/`_revinclude` token of the form "Source:param" or
    # "Source:param:TargetType" and resolves it against the allow-list.
    # Returns { source_type:, param:, definition:, target_type: } or nil when the
    # token is unknown/unsupported (caller ignores nil).
    def lookup(token)
      return nil if token.blank?

      source_type, param, target_type = token.split(":", 3)
      return nil if source_type.blank? || param.blank?

      params_map = MAP[source_type]
      return nil unless params_map

      definition = params_map[param]
      return nil unless definition

      # Resolve aliases (e.g. "patient" -> "subject") to the canonical definition.
      if definition[:alias]
        param = definition[:alias]
        definition = params_map[param]
        return nil unless definition
      end

      # An optional third segment constrains the target type; reject if not allowed.
      # Canonical definitions have a single :target instead of :targets.
      allowed_targets = definition[:canonical] ? [definition[:target]] : definition[:targets]
      return nil if target_type.present? && !allowed_targets.include?(target_type)

      {
        source_type: source_type,
        param: param,
        definition: definition,
        target_type: target_type.presence
      }
    end
  end
end
