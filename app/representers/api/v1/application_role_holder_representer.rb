module Api::V1
  class ApplicationRoleHolderRepresenter < Roar::Decorator
    include Roar::JSON

    property :uuid,
             type: String,
             readable: true,
             writeable: false,
             schema_info: { required: true, description: "The User's UUID" }

    property :name,
             type: String,
             readable: true,
             writeable: false,
             schema_info: { description: "The User's full name, or their username when they have no name" }

    collection :emails,
               type: String,
               readable: true,
               writeable: false,
               schema_info: { required: true, description: "The User's verified email addresses" }

    collection :roles,
               type: String,
               readable: true,
               writeable: false,
               render_empty: true,
               skip_render: ->(represented:, **) { represented.roles.nil? },
               schema_info: { description: "The User's roles on the application. Left out for administrators" }
  end
end
