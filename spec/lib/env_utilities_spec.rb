require 'rails_helper'

RSpec.describe EnvUtilities do
  describe '.flag' do
    around do |example|
      original = ENV['FLAG_UNDER_TEST']
      example.run
    ensure
      ENV['FLAG_UNDER_TEST'] = original
    end

    def flag_for(value)
      ENV['FLAG_UNDER_TEST'] = value
      described_class.flag('FLAG_UNDER_TEST')
    end

    %w[true 1 yes y on TRUE Yes ON].each do |value|
      it("reads #{value.inspect} as true") { expect(flag_for(value)).to be true }
    end

    it('ignores whitespace around a true value') { expect(flag_for("  true\n")).to be true }
    it('ignores whitespace around a false value') { expect(flag_for(' off ')).to be false }

    ['false', '0', 'no', 'n', 'off', 'FALSE', 'No', '', '   ', nil].each do |value|
      it("reads #{value.inspect} as false") { expect(flag_for(value)).to be false }
    end

    %w[ture tru 2 maybe t f nope].each do |value|
      it "rejects #{value.inspect}, naming the variable, the value and the accepted values" do
        expect { flag_for(value) }.to raise_error(
          described_class::InvalidFlag,
          /FLAG_UNDER_TEST="#{value}".*true, 1, yes, y, on.*false, 0, no, n, off/
        )
      end
    end
  end
end
