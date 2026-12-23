require 'rails_helper'

feature 'Resend countdown on the staff and learner PIN screens', js: true do
  before { turn_on_educator_feature_flag }

  let(:countdown) { /\ASend it again in \d+s\z/ }

  it 'counts down for staff' do
    visit staff_signup_path
    fill_in 'signup_first_name', with: 'Ada'
    fill_in 'signup_last_name', with: 'Lovelace'
    fill_in 'signup_email', with: 'ada.staff@rice.edu'
    fill_in 'signup_password', with: 'password123'
    submit_signup_form

    expect(page).to have_css('button:disabled', text: countdown)
  end

  it 'counts down for lifelong learners' do
    visit newflow_signup_learner_path
    fill_in 'signup_email', with: 'ada.learner@rice.edu'
    fill_in 'signup_password', with: 'password123'
    click_button I18n.t(:"login_signup_form.learner_create_account_button")

    expect(page).to have_css('button:disabled', text: countdown)
  end
end
