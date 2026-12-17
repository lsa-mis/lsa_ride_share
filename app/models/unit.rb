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

class Unit < ApplicationRecord
  has_many :programs
  has_many :cars
  has_many :unit_preferences, dependent: :destroy
  has_many :faculty_surveys
  
  validates_presence_of :name, :ldap_group
  validates :name, :ldap_group, uniqueness: { case_sensitive: false }

  DEFAULT_NOTIFICATION_EMAIL = "lsa-rideshare-admins@umich.edu".freeze

  def notification_email
    preference_value("notification_email").presence || DEFAULT_NOTIFICATION_EMAIL
  end

  def contact_phone
    preference_value("contact_phone").presence || ""
  end

  private

    # uses preloaded unit_preferences when available (e.g. Unit.includes(:unit_preferences))
    def preference_value(name)
      if unit_preferences.loaded?
        unit_preferences.find { |preference| preference.name == name }&.value
      else
        unit_preferences.find_by(name: name)&.value
      end
    end

end
