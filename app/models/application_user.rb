class ApplicationUser < ApplicationRecord
  belongs_to :application, class_name: 'Doorkeeper::Application',
                           inverse_of: :application_users
  belongs_to :user, inverse_of: :application_users

  belongs_to :default_contact_info, optional: true, class_name: 'ContactInfo'

  validates_presence_of :application
  validates_uniqueness_of :user_id, scope: :application_id
  validate :contact_info_belongs_to_user

  # { application_id => { role => number of people } }, most common role first
  def self.role_counts
    rows = where("roles <> '{}'")
      .joins('CROSS JOIN LATERAL unnest(roles) AS role')
      .where("role <> ''")
      .group(:application_id, 'role')
      .order(Arel.sql('COUNT(DISTINCT user_id) DESC, role'))
      .pluck(:application_id, Arel.sql('role'), Arel.sql('COUNT(DISTINCT user_id)'))

    rows.each_with_object({}) do |(application_id, role, count), counts|
      (counts[application_id] ||= {})[role] = count
    end
  end

  def contact_info_belongs_to_user
    return if default_contact_info.nil? || default_contact_info.user == user
    errors.add(:default_contact_info, 'must belong to the given user.')
    false
  end
end
