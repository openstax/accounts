require 'rails_helper'
require 'rake'

describe 'accounts:repair_security_log_event_types' do
  include_context 'rake'

  around do |example|
    ENV['DRY_RUN'] = 'true'
    example.run
  ensure
    ENV.delete('DRY_RUN')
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
end
