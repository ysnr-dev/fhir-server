# Immunization を次回接種予定日(next-dose-date)で検索できるようにする。抽出列は書き込み時にしか
# 埋まらないので、既存の接種記録はここで content から起こす(本番には Shell が無い)。
class AddNextDoseDateToImmunizations < ActiveRecord::Migration[7.0]
  # Table-scoped stub so the backfill never depends on the real model.
  class MigrationImmunization < ActiveRecord::Base
    self.table_name = "immunizations"
  end

  # Fhir::ExtractionDefinitions::Immunization::NEXT_DOSE_EXTENSION_URLS と同じ。
  NEXT_DOSE_EXTENSION_URLS = %w[
    http://jpfhir.jp/fhir/core/Extension/StructureDefinition/JP_Immunization_DueDateOfNextDose
  ].freeze

  def up
    add_column :immunizations, :next_dose_date, :date
    add_index :immunizations, :next_dose_date

    MigrationImmunization.reset_column_information
    backfill
  end

  def down
    remove_index :immunizations, :next_dose_date
    remove_column :immunizations, :next_dose_date
  end

  private

  # 無料枠は RAM 512MB なので、小さめのバッチで回す。
  def backfill
    MigrationImmunization
      .where("content ? 'extension'")
      .find_each(batch_size: 200) do |record|
        date = next_dose_date(record.content["extension"])
        record.update_columns(next_dose_date: date) if date
      end
  end

  # Fhir::FieldExtractor.extension_date と同じ規則(この拡張は日まで入る)。
  def next_dose_date(extensions)
    extension = Array(extensions).find do |element|
      element.is_a?(Hash) && NEXT_DOSE_EXTENSION_URLS.include?(element["url"])
    end
    Date.iso8601(extension["valueDate"]) if extension && extension["valueDate"].present?
  rescue ArgumentError
    nil
  end
end
