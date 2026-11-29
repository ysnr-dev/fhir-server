# 氏名検索(Patient / Practitioner / RelatedPerson の name)を、ひらがな・カタカナ、半角・全角、
# 姓名の間の空白の有無によらず当たるようにする。name_text の中身をかな正規化した形に変えたので、
# 既存の行を content から作り直す(抽出列は書き込み時にしか埋まらず、本番には Shell が無い)。
class FoldKanaInNameText < ActiveRecord::Migration[7.0]
  TABLES = %w[patients practitioners related_people].freeze

  def up
    TABLES.each do |table|
      # Table-scoped stub so the backfill never depends on the real model.
      stub = Class.new(ActiveRecord::Base) { self.table_name = table }
      stub.where("content ? 'name'").find_each(batch_size: 200) do |record|
        record.update_columns(name_text: Fhir::FieldExtractor.searchable_names(record.content["name"]))
      end
    end
  end

  # 元の形(すべての表記を空白でつないだだけ)に戻す。
  def down
    TABLES.each do |table|
      stub = Class.new(ActiveRecord::Base) { self.table_name = table }
      stub.where("content ? 'name'").find_each(batch_size: 200) do |record|
        record.update_columns(name_text: Fhir::FieldExtractor.all_name_representations(record.content["name"]))
      end
    end
  end
end
