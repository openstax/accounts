require 'rails_helper'
require 'rake'

describe 'accounts:repair_security_log_event_types' do
  include_context 'rake'

  around do |example|
    ENV['DRY_RUN'] = 'true'
    example.run
  ensure
    ENV.delete('DRY_RUN')
    ENV.delete('UNDO')
  end

  it 'prints each change with the name a row shows now and the name it will show' do
    allow(RepairSecurityLogEventTypes).to receive(:call).with(dry_run: true, undo: false)
                                                        .and_return(
                                                          'v3.0.0 to v9.3.0' => { '45 -> 46' => 2 },
                                                          'v9.3.1 to v9.3.2' => 'already repaired'
                                                        )

    expect { subject.invoke }.to output(
      a_string_including(
        '45 -> 46  trusted_launch_removed -> student_signed_up  2',
        'v9.3.1 to v9.3.2: already repaired, skipped',
        'DRY RUN -- no rows changed.'
      )
    ).to_stdout
  end

  describe 'against real rows' do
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
    let(:old_row_id) { 1_000_001 }

    def insert_log(id, type, at, data = '{}')
      connection.execute(
        'INSERT INTO security_logs (id, event_type, event_data, created_at) ' \
        "VALUES (#{id}, #{type}, #{connection.quote(data)}, #{connection.quote(at)})"
      )
    end

    def stored_types
      connection.select_rows('SELECT id, event_type FROM security_logs ORDER BY id')
    end

    before do
      fingerprint_rows.each { |id, type, at, data| insert_log(id, type, at, data || '{}') }
      insert_log(old_row_id, 45, Time.utc(2021, 1, 4))
    end

    it 'treats DRY_RUN=1 as a dry run and changes no rows' do
      ENV['DRY_RUN'] = '1'
      before_rows = stored_types

      expect { subject.invoke }.to output(/DRY RUN -- no rows changed\./).to_stdout
      expect(stored_types).to eq(before_rows)
    end

    it 'aborts on a mistyped DRY_RUN without changing rows' do
      ENV['DRY_RUN'] = 'ture'
      before_rows = stored_types

      expect { subject.invoke }.to raise_error(EnvUtilities::InvalidFlag, /DRY_RUN="ture"/)
      expect(stored_types).to eq(before_rows)
    end

    it 'aborts on a mistyped UNDO without changing rows' do
      ENV['DRY_RUN'] = 'false'
      ENV['UNDO'] = 'tru'
      before_rows = stored_types

      expect { subject.invoke }.to raise_error(EnvUtilities::InvalidFlag, /UNDO="tru"/)
      expect(stored_types).to eq(before_rows)
    end

    it 'writes when DRY_RUN is explicitly off' do
      ENV['DRY_RUN'] = 'no'

      expect { subject.invoke }.to output(/Done\./).to_stdout
      row = connection.select_value("SELECT event_type FROM security_logs WHERE id = #{old_row_id}")
      expect(row).to eq(46)
    end
  end
end
