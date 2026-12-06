# Device を UDI の DI(GTIN)・ロット・シリアルで検索できるようにする(植込み機器の回収時の逆引き)。
# 抽出列は書き込み時にしか埋まらないので、既存の機器はここで content から起こす(本番には Shell が無い)。
class AddUdiLotSerialToDevices < ActiveRecord::Migration[7.0]
  # Table-scoped stub so the backfill never depends on the real model.
  class MigrationDevice < ActiveRecord::Base
    self.table_name = "devices"
  end

  def up
    add_column :devices, :udi_di, :string
    add_column :devices, :lot_number, :string
    add_column :devices, :serial_number, :string
    add_index :devices, :udi_di
    add_index :devices, :lot_number
    add_index :devices, :serial_number

    MigrationDevice.reset_column_information
    backfill
  end

  def down
    remove_index :devices, :serial_number
    remove_index :devices, :lot_number
    remove_index :devices, :udi_di
    remove_column :devices, :serial_number
    remove_column :devices, :lot_number
    remove_column :devices, :udi_di
  end

  private

  # 無料枠は RAM 512MB なので、小さめのバッチで回す。
  def backfill
    MigrationDevice
      .where("content ?| array['udiCarrier', 'lotNumber', 'serialNumber']")
      .find_each(batch_size: 200) do |record|
        content = record.content
        carrier = Array(content["udiCarrier"]).first
        record.update_columns(
          udi_di: carrier.is_a?(Hash) ? carrier["deviceIdentifier"] : nil,
          lot_number: content["lotNumber"],
          serial_number: content["serialNumber"]
        )
      end
  end
end
