module Api::V1
  class ApplicationRolesRepresenter < Roar::Decorator
    include Roar::JSON

    collection :applications,
               readable: true,
               writeable: false,
               schema_info: {
                 required: true,
                 description: "Every application, with an empty `users` when nobody has a role on it"
               } do
      include Roar::JSON

      property :id, type: Integer, readable: true, writeable: false, schema_info: { required: true }
      property :name, type: String, readable: true, writeable: false, schema_info: { required: true }
      collection :users, extend: ApplicationRoleHolderRepresenter, readable: true, writeable: false,
                         schema_info: { required: true }
    end

    collection :administrators,
               extend: ApplicationRoleHolderRepresenter,
               readable: true,
               writeable: false,
               schema_info: { required: true, description: "The Accounts administrators" }
  end
end
