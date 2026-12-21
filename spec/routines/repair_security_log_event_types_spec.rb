require 'rails_helper'

RSpec.describe RepairSecurityLogEventTypes do
  let(:connection) { ActiveRecord::Base.connection }
  let(:fingerprint_rows) do
    [
      [633_670_276, 71, Time.utc(2021, 9, 7, 20, 53, 31)],
      [633_670_293, 72, Time.utc(2021, 9, 7, 20, 56, 15)],
      [634_442_702, 65, Time.utc(2021, 10, 22, 13, 18, 1), '{"form_name":"educator_sheerid_form"}'],
      [634_442_709, 73, Time.utc(2021, 10, 22, 13, 22, 51)],
      [635_712_599, 54, Time.utc(2022, 2, 23, 14, 34, 56)],
      [635_712_603, 79, Time.utc(2022, 2, 23, 14, 35, 36)]
    ]
  end

  def stored_log(event_type, at, data = '{}', id: nil)
    @next_id = (@next_id || 1_000_000) + 1
    id ||= @next_id
    connection.execute(
      'INSERT INTO security_logs (id, event_type, event_data, created_at) ' \
      "VALUES (#{id}, #{event_type}, #{connection.quote(data)}, #{connection.quote(at)})"
    )
    id
  end

  def event_name(id)
    SecurityLog.unscoped.find(id).event_type
  end

  def stored_type(id)
    connection.select_value("SELECT event_type FROM security_logs WHERE id = #{id}")
  end

  context 'on a database with production history' do
    before do
      fingerprint_rows.each { |id, type, at, data| stored_log(type, at, data || '{}', id: id) }
    end

    let!(:rows) do
      {
        signup_2021: stored_log(45, Time.utc(2021, 1, 4)),
        signup_form_view: stored_log(65, Time.utc(2021, 1, 4), '{"form_name":"signup_done"}'),
        sheerid_form_view_2020: stored_log(65, Time.utc(2020, 7, 1)),
        activated_before_v9_3_1: stored_log(71, Time.utc(2021, 9, 7, 20, 53)),
        unshifted_sign_in: stored_log(4, Time.utc(2021, 1, 4)),
        sf_lead_update_v9_3: stored_log(70, Time.utc(2021, 9, 10)),
        began_signup_v10: stored_log(62, Time.utc(2021, 11, 1)),
        contact_info_v11: stored_log(80, Time.utc(2022, 2, 20)),
        after_v12: stored_log(45, Time.utc(2022, 2, 23, 14, 36))
      }
    end

    it 'renames each era by the numbering that was live in production when it was written' do
      expect(described_class.call).to eq(
        'v3.0.0 to v9.3.0' => 5, 'v9.3.1 to v9.3.2' => 3, 'v10.0.0 to v11.3.1' => 4
      )
      expect(rows.transform_values { |id| event_name(id) }).to eq(
        signup_2021: 'student_signed_up',
        signup_form_view: 'user_viewed_signup_form',
        sheerid_form_view_2020: 'user_viewed_sheerid_form',
        activated_before_v9_3_1: 'user_became_activated',
        unshifted_sign_in: 'sign_in_successful',
        sf_lead_update_v9_3: 'update_salesforce_lead',
        began_signup_v10: 'educator_began_signup',
        contact_info_v11: 'update_user_contact_info',
        after_v12: 'trusted_launch_removed'
      )
    end

    it 'changes nothing on a dry run and reports what would change' do
      result = described_class.call(dry_run: true)

      expect(stored_type(rows[:signup_2021])).to eq(45)
      expect(result['v3.0.0 to v9.3.0']).to include('45 -> 46' => 1, '65 -> 68' => 1)
      expect(result['v10.0.0 to v11.3.1']).to include('62 -> 63' => 1, '80 -> 83' => 1)
    end

    it 'skips an era it already repaired' do
      described_class.call

      expect(described_class.call.values).to all(eq('already repaired'))
      expect(described_class.call(dry_run: true).values).to all(eq('already repaired'))
      expect(event_name(rows[:signup_2021])).to eq('student_signed_up')
    end

    it 'puts the old integers back on undo, and only after a repair' do
      expect(described_class.call(undo: true).values).to all(eq('not repaired'))
      described_class.call
      expect(described_class.call(undo: true, dry_run: true)['v3.0.0 to v9.3.0'])
        .to include('46 -> 45' => 1, '67 -> 65' => 1, '68 -> 65' => 1)

      described_class.call(undo: true)

      expect(rows.values.map { |id| stored_type(id) }).to eq([45, 65, 65, 71, 4, 70, 62, 80, 45])
      expect(described_class.call(undo: true).values).to all(eq('not repaired'))
    end

    it 'refuses an era with a row numbered past the end of its numbering' do
      stored_log(72, Time.utc(2021, 1, 4))

      expect { described_class.call }
        .to raise_error(described_class::WrongDatabase, /v3.0.0 to v9.3.0/)
      expect(stored_type(rows[:signup_2021])).to eq(45)
    end

    it 'refuses an era whose fingerprint rows disagree' do
      described_class.call
      connection.execute('UPDATE security_logs SET event_type = 72 WHERE id = 633670293')

      expect { described_class.call }
        .to raise_error(described_class::WrongDatabase, /v9.3.1 to v9.3.2/)
    end
  end

  it 'refuses to run against a database whose history is not production' do
    id = stored_log(45, Time.utc(2021, 1, 4))

    expect { described_class.call }.to raise_error(described_class::WrongDatabase)
    expect(stored_type(id)).to eq(45)
  end
end
