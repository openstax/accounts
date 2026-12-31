module Newflow
  class SchoolsController < BaseController

    skip_before_action :set_active_banners
    # The signup pages that call this skip them too.
    fine_print_skip :general_terms_of_use, :privacy_policy

    def index
      schools =
        params[:domain].present? ? Sfapi::SchoolsForDomain.call(params[:domain]) : School.search(params[:q])
      render json: schools.map { |school|
        { id: school.id, name: school.name, city: school.city, state: school.state }
      }
    end

  end
end
