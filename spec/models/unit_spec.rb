# == Schema Information
#
# Table name: units
#
#  id         :bigint           not null, primary key
#  name       :string
#  ldap_group :string
#  created_at :datetime         not null
#  updated_at :datetime         not null
#
require 'rails_helper'

RSpec.describe Unit, type: :model do

  context "the Factory" do
    it 'is valid' do
      expect(build(:unit)).to be_valid
    end
  end

  context "create unit with all required fields present" do
    it 'is valid' do
      expect(create(:unit)).to be_valid
    end
  end

  context "create unit without a name" do
    it 'raise error "ActiveRecord::RecordInvalid: Validation failed: Name can\'t be blank"' do
      expect { FactoryBot.create(:unit, name: nil) }.to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Name can't be blank")
    end
  end

  context "create unit without a ldap_group" do
    it 'raise error "ActiveRecord::RecordInvalid: Validation failed: Ldap group can\'t be blank"' do
      expect { FactoryBot.create(:unit, ldap_group: nil) }.to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Ldap group can't be blank")
    end
  end

  describe "contact preferences" do
    let(:unit) { create(:unit) }

    def add_preference(name, value)
      create(:unit_preference, unit: unit, name: name, value: value, pref_type: :string, description: name)
    end

    describe "#notification_email" do
      it "returns the unit's notification email preference" do
        add_preference("notification_email", "unit@umich.edu")
        expect(unit.notification_email).to eq("unit@umich.edu")
      end

      it "falls back to the default when the preference is blank" do
        add_preference("notification_email", "")
        expect(unit.notification_email).to eq(Unit::DEFAULT_NOTIFICATION_EMAIL)
      end

      it "falls back to the default when the preference is missing" do
        expect(unit.notification_email).to eq(Unit::DEFAULT_NOTIFICATION_EMAIL)
      end
    end

    describe "#contact_phone" do
      it "returns the unit's contact phone preference" do
        add_preference("contact_phone", "734-555-0100")
        expect(unit.contact_phone).to eq("734-555-0100")
      end

      it "returns an empty string when the preference is missing" do
        expect(unit.contact_phone).to eq("")
      end
    end
  end

end
