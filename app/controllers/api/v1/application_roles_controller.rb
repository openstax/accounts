class Api::V1::ApplicationRolesController < Api::V1::ApiController
  resource_description do
    api_versions "v1"
    short_description 'Lists who has which role on which application.'
    description <<-EOS
      Requires an Oauth token obtained through the Client Credentials flow, for an
      application with the "Can read application roles" permission.
    EOS
  end

  api :GET, '/application_roles', 'Lists everyone with a role on any application, and the Accounts administrators.'
  description <<-EOS
    #{json_schema(Api::V1::ApplicationRolesRepresenter, include: :readable)}
  EOS
  def index
    OSU::AccessPolicy.require_action_allowed!(:read_all_roles, current_api_user, ApplicationUser)
    respond_with ListApplicationRoleHolders.call.outputs,
                 represent_with: Api::V1::ApplicationRolesRepresenter, location: nil
  end
end
