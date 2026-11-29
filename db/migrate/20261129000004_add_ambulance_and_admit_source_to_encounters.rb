# Encounter を救急搬送で数えられるようにする(検索パラメータ ambulance / admit-source)。抽出列と
# resource_tokens は書き込み時にしか埋まらないので、既存の Encounter はここで content から起こす
# (本番には Shell が無く rake を流せない)。
class AddAmbulanceAndAdmitSourceToEncounters < ActiveRecord::Migration[7.0]
  # Table-scoped stubs so the backfill never depends on the real models.
  class MigrationEncounter < ActiveRecord::Base
    self.table_name = "encounters"
  end

  class MigrationResourceToken < ActiveRecord::Base
    self.table_name = "resource_tokens"
  end

  AMBULANCE_URL = "http://fhir-client.local/StructureDefinition/encounter-ambulance".freeze

  def up
    add_column :encounters, :ambulance, :boolean
    MigrationEncounter.reset_column_information
    delete_admit_source_tokens

    now = Time.current
    # 無料枠は RAM 512MB なので、小さめのバッチで回す。
    MigrationEncounter.where("content ? 'extension' OR content ? 'hospitalization'")
                      .find_in_batches(batch_size: 200) do |batch|
      batch.each do |encounter|
        ambulance = ambulance_of(encounter.content)
        encounter.update_columns(ambulance: ambulance) unless ambulance.nil?
      end
      rows = batch.flat_map { |encounter| token_rows(encounter, now) }
      MigrationResourceToken.insert_all(rows) if rows.any?
    end
  end

  def down
    delete_admit_source_tokens
    remove_column :encounters, :ambulance
  end

  private

  def delete_admit_source_tokens
    MigrationResourceToken.where(resource_type: "Encounter", param_name: "admit-source").delete_all
  end

  # Fhir::FieldExtractor.extension_boolean と同じ結果。
  def ambulance_of(content)
    extension = Array(content["extension"]).find { |e| e.is_a?(Hash) && e["url"] == AMBULANCE_URL }
    value = extension && extension["valueBoolean"]
    [true, false].include?(value) ? value : nil
  end

  # Fhir::TokenExtractor の :codeable_concept と同じ結果(coding ごとに 1 行、code が空なら無し、
  # 空 system は nil に正規化、同じ組は 1 行)。
  def token_rows(encounter, now)
    codings = Array(encounter.content.dig("hospitalization", "admitSource", "coding"))
    codings.filter_map do |coding|
      next unless coding.is_a?(Hash) && coding["code"].present?

      [coding["system"].presence, coding["code"]]
    end.uniq.map do |system, code|
      { resource_type: "Encounter", resource_id: encounter.id, param_name: "admit-source",
        system: system, code: code, created_at: now, updated_at: now }
    end
  end
end
