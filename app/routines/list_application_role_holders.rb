# Everyone with a role on any application, plus the Accounts administrators.
class ListApplicationRoleHolders
  lev_routine transaction: :no_transaction

  Holder = Struct.new(:uuid, :name, :emails, :roles, keyword_init: true)
  ApplicationHolders = Struct.new(:id, :name, :users, keyword_init: true)

  protected

  def exec
    application_users = ApplicationUser
      .joins(:user)
      .where("application_users.roles <> '{}'")
      .preload(user: :email_addresses)
      .order(:user_id)
      .group_by(&:application_id)

    # Applications nobody has a role on are listed too, so a caller can tell "nobody" from "no such app".
    outputs.applications = Doorkeeper::Application.order(:name, :id).pluck(:id, :name).map do |id, name|
      users = application_users.fetch(id, []).filter_map do |application_user|
        roles = application_user.roles.reject(&:blank?).uniq
        holder(application_user.user, roles) if roles.any?
      end
      ApplicationHolders.new(id: id, name: name, users: users)
    end

    outputs.administrators = User.where(is_administrator: true, is_deleted: [false, nil])
                                 .preload(:email_addresses).order(:id).map { |user| holder(user) }
  end

  def holder(user, roles = nil)
    Holder.new(
      uuid: user.uuid, name: user.name, roles: roles,
      emails: user.email_addresses.select(&:verified).map(&:value)
    )
  end
end
