class SetAppRoleLists < ActiveRecord::Migration[6.1]
  class Application < ActiveRecord::Base
    self.table_name = 'oauth_applications'
  end

  # The roles each app's code checks (the CMS: its Wagtail groups that have members), Dec 2026.
  ROLES = {
    'OpenStax CMS' => [
      'admin', 'staff', 'Content Managers', 'Content Provider', 'Customer Experience',
      'Editorial Vendor', 'Editors', 'Fundraising', 'Marketing', 'Modify Resources',
      'Redirect Manager', 'Research', 'Tech Partner Manager'
    ],
    'staxpass' => %w[admin admin-read admin-products admin-codes admin-access admin-cs customer-service],
    'assignments' => %w[admin admin-read admin-cs customer-service],
    'ancillaries' => %w[admin content-admin content-manager],
    'assessment-items' => %w[admin author],
    'promptly' => %w[admin user],
    'assessments' => %w[admin],
    'lrs2' => %w[admin],
    'pollinator' => %w[admin]
  }.freeze

  def up
    ROLES.each do |name, roles|
      count = Application.where(name: name).where("available_roles = '{}'")
                         .update_all(available_roles: roles)
      say "#{name}: role list set on #{count} app(s)"
    end
  end

  def down; end
end
