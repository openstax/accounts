require 'rails_helper'

describe Settings::SheerId, type: :lib do
  let(:default_id) { described_class::DEFAULT_PROGRAM_ID }

  def stub_deployment(rails_env:, environment_name:, program_id: nil)
    allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new(rails_env))
    allow(Rails.application.secrets).to receive(:environment_name).and_return(environment_name)
    stub_const('ENV', ENV.to_h.merge('SHEERID_PROGRAM_ID' => program_id))
  end

  describe '.program_id' do
    it 'uses SHEERID_PROGRAM_ID when it is set, even on the live site' do
      stub_deployment(rails_env: 'production', environment_name: 'production', program_id: 'abc123')

      expect(described_class.program_id).to eq 'abc123'
    end

    it 'falls back to the default program in development and test' do
      stub_deployment(rails_env: 'test', environment_name: nil)

      expect(described_class.program_id).to eq default_id
    end

    it 'falls back to the default program on QA and staging, which also run as production' do
      %w[qa staging].each do |name|
        stub_deployment(rails_env: 'production', environment_name: name)

        expect(described_class.program_id).to eq default_id
      end
    end

    it 'refuses the default program on the live site' do
      stub_deployment(rails_env: 'production', environment_name: 'production')

      expect { described_class.program_id }.to raise_error(/SHEERID_PROGRAM_ID must be set/)
    end

    it 'treats both production and prod as the live site' do
      %w[production prod].each do |name|
        stub_deployment(rails_env: 'production', environment_name: name)

        expect { described_class.program_id }.to raise_error(/SHEERID_PROGRAM_ID must be set/)
      end
    end

    it 'treats a production deploy with no environment name as the live site' do
      [nil, ''].each do |name|
        stub_deployment(rails_env: 'production', environment_name: name)

        expect { described_class.program_id }.to raise_error(/SHEERID_PROGRAM_ID must be set/)
      end
    end

    it 'treats a blank SHEERID_PROGRAM_ID as unset' do
      stub_deployment(rails_env: 'production', environment_name: 'production', program_id: '')

      expect { described_class.program_id }.to raise_error(/SHEERID_PROGRAM_ID must be set/)
    end
  end

  describe '.verification_url' do
    it 'points at the program on the SheerID origin' do
      stub_deployment(rails_env: 'test', environment_name: nil, program_id: 'abc123')

      expect(described_class.verification_url).to eq 'https://services.sheerid.com/verify/abc123/'
    end
  end
end
