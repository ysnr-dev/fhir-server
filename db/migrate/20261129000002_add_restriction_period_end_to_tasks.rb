# Task を期限(restriction.period.end)で検索・並べ替えできるようにする(検索パラメータ due)。抽出列は
# 書き込み時にしか埋まらないので、既存の Task はここで content から起こす(本番には Shell が無い)。
class AddRestrictionPeriodEndToTasks < ActiveRecord::Migration[7.0]
  # Table-scoped stub so the backfill never depends on the real model.
  class MigrationTask < ActiveRecord::Base
    self.table_name = "tasks"
  end

  def up
    add_column :tasks, :restriction_period_end, :datetime
    add_index :tasks, :restriction_period_end

    MigrationTask.reset_column_information
    MigrationTask
      .where("content ? 'restriction'")
      .find_each(batch_size: 200) do |record|
        time = Fhir::FieldExtractor.datetime(record.content.dig("restriction", "period", "end"))
        record.update_columns(restriction_period_end: time) if time
      end
  end

  def down
    remove_index :tasks, :restriction_period_end
    remove_column :tasks, :restriction_period_end
  end
end
