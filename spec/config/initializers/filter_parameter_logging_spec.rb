require 'rails_helper'

RSpec.describe 'filtered log parameters' do
  let(:filter) { ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters) }

  it 'masks signup PINs, OAuth state and signed-params signatures' do
    filtered = filter.filter(
      'confirm' => { 'pin' => +'123456' },
      'state' => +'signed-state',
      'sp' => { 'signature' => +'abc' }
    )

    expect(filtered.to_json).not_to match(/123456|signed-state|abc/)
  end

  it 'leaves parameters whose names only contain those words' do
    expect(filter.filter('school_state' => +'Texas', 'opinion' => +'good'))
      .to eq('school_state' => 'Texas', 'opinion' => 'good')
  end
end
