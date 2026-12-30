//= require jquery
//= require jquery_ujs
//= require bootstrap
//= require ../vendor/underscore
//= require ../vendor/mailcheck
//= require ./newflow_ui
//= require ./school_autocomplete
//= require ./pin_code_boxes
//= require ./step_progress
//= require ./educator_signup_email_validations
//= require ./educator_complete_dynamic
//= require ./staff_signup
//= require ./recaptcha_submit
//= require ./cooldown_button
//= require intlTelInput
//= require multiselect
//= require libphonenumber/utils
//= require ./phone-number
//= require_self

$(document).ready(function(){
  // The escape-hatch button_to forms can precede the step's own form; focusing
  // one would leave a stray Enter away from switching account type.
  $('form:not(.signup-alternatives__form):first *:input[type!=hidden]:first').focus();

  // On a phone the resend result can be below the fold; focusing scrolls to it.
  $('.signup-alternatives__result .newflow-message').focus();

  $('[data-toggle="tooltip"]').tooltip()

  // Toggle show/hide password field
  $("#password-show-hide-button").click(function (e) {
    $(".toggle-show-hide").toggle();

    var password_field = $('[name$="[password]"]')[0];
    if ($(password_field).attr("type") == "password") {
      $(password_field).attr("type", "text");
      if (typeof gaShowHide === "function") {
        gaShowHide('Show');
      }

    } else {
      $(password_field).attr("type", "password");
      if (typeof gaShowHide === "function") {
        gaShowHide('Hide');
      }
    }
  });

  // Validate phone number
  let input = document.querySelector(".int-country-code");
  if ( input !== null ) {
    let form = input.closest('form');
    let telInput = intlTelInput(input, {
      formatOnInit: true,
      preferredCountries: ['us', 'pl']
    });

    function step1_submit(event) {
      let phone_num = telInput.getNumber();
      $(".int-country-code").val(phone_num);
      let country_code = telInput.getSelectedCountryData().dialCode;
      $('#signup_country_code').val(country_code)
      return true;
    }
    form.addEventListener('submit', step1_submit);
  }
});
