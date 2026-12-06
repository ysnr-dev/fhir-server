# Observation を valueCodeableConcept で引けるようにする(検索パラメータ value-concept)。
# resource_tokens は書き込み時にしか埋まらないので、既存の Observation はここで content から起こす
# (本番には Shell が無く rake を流せない)。先に value-concept の行を消すので再実行しても同じ結果になる。
class BackfillObservationValueConceptTokens < ActiveRecord::Migration[7.0]
  # Table-scoped stubs so the backfill never depends on the real models.
  class MigrationObservation < ActiveRecord::Base
    self.table_name = "observations"
  end

  class MigrationResourceToken < ActiveRecord::Base
    self.table_name = "resource_tokens"
  end

  PARAM_NAME = "value-concept".freeze

  def up
    delete_tokens

    now = Time.current
    # 無料枠は RAM 512MB なので、小さめのバッチで回す。
    MigrationObservation.where("content ? 'valueCodeableConcept'").find_in_batches(batch_size: 200) do |batch|
      rows = batch.flat_map { |observation| token_rows(observation, now) }
      MigrationResourceToken.insert_all(rows) if rows.any?
    end
  end

  def down
    delete_tokens
  end

  private

  def delete_tokens
    MigrationResourceToken.where(resource_type: "Observation", param_name: PARAM_NAME).delete_all
  end

  # Fhir::TokenExtractor の :codeable_concept と同じ結果(coding ごとに 1 行、code が空なら無し、
  # 空 system は nil に正規化、同じ組は 1 行)。
  def token_rows(observation, now)
    codings = Array(observation.content.dig("valueCodeableConcept", "coding"))
    codings.filter_map do |coding|
      next unless coding.is_a?(Hash) && coding["code"].present?

      [coding["system"].presence, coding["code"]]
    end.uniq.map do |system, code|
      { resource_type: "Observation", resource_id: observation.id, param_name: PARAM_NAME,
        system: system, code: code, created_at: now, updated_at: now }
    end
  end
end
