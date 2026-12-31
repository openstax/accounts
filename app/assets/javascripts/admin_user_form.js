(function() {
  'use strict';

  $(function() {
    var form = document.getElementById('admin-user-form');
    if (!form) { return; }

    var $form = $(form);
    var $saveBar = $('.user-details-save-bar');
    var $status = $saveBar.find('.user-details-save-bar__status');
    var savedState = serializeForm();
    // The page re-rendered after a failed save shows values the database doesn't have.
    var saveFailed = $form.data('save-failed') === true;
    var submitting = false;

    // This jQuery's serialize() includes fields in a disabled fieldset; FormData is what the browser submits.
    function serializeForm() {
      return new URLSearchParams(new FormData(form)).toString();
    }

    function hasUnsavedChanges() {
      return saveFailed || serializeForm() !== savedState;
    }

    function refreshSaveBar() {
      var unsaved = hasUnsavedChanges();
      var message = unsaved ? 'You have unsaved changes' : 'No unsaved changes';
      $saveBar.toggleClass('is-unsaved', unsaved);
      if ($status.text() !== message) { $status.text(message); }
    }

    $form.on('input change focusout', refreshSaveBar);
    $form.on('submit', function() {
      // false also keeps rails-ujs from disabling the Save button.
      if (!confirmNewRoles()) { return false; }
      submitting = true;
      return undefined;
    });

    // Browsers restore typed values when you come back with the Back button.
    $(window).on('pageshow', function() {
      submitting = false;
      refreshSaveBar();
    });

    $(window).on('beforeunload', function(event) {
      if (submitting || !hasUnsavedChanges()) { return undefined; }
      event.preventDefault();
      return 'You have unsaved changes.';
    });

    OxSchoolAutocomplete.attach('.school-autocomplete');

    $('#remove-salesforce-contact').on('click', function() {
      if (!window.confirm('Remove the linked Salesforce contact? This also saves any other changes you have made on this page.')) {
        return;
      }
      var $contactId = $('#user_salesforce_contact_id');
      var typedId = $contactId.val();
      $contactId.val('remove');
      $form.trigger('submit');
      if (!submitting) { $contactId.val(typedId); }
    });

    var $consentFields = $('#consent-preferences-fields');

    // A disabled fieldset isn't submitted, which tells the server to leave the preferences alone.
    function editConsent(editing) {
      $consentFields.prop('disabled', !editing).toggleClass('hidden', !editing);
      $('#consent-preferences-current').toggleClass('hidden', editing);
      refreshSaveBar();
    }

    $('#change-consent-preferences').on('click', function() {
      editConsent(true);
      $consentFields.find('input:not(:disabled):checkbox').first().trigger('focus');
    });

    $('#cancel-consent-preferences').on('click', function() {
      // After a refused save, defaultChecked is the refused choice.
      $consentFields.find('[data-recorded]').each(function() {
        this.checked = this.getAttribute('data-recorded') === 'true';
      });
      editConsent(false);
      $('#change-consent-preferences').trigger('focus');
    });

    var $applications = $('#application-users-list');
    var $applicationSelect = $('#add-application-select');
    var $addApplication = $('#add-application');
    var nextApplicationIndex = $applications.find('.application-user').length;

    // "Content Manager", "content managers" and "content-managers" all come out the same.
    function looseRole(role) {
      return role.toLowerCase().replace(/[^a-z0-9]/g, '').replace(/s$/, '');
    }

    // Apps match role names exactly, so a misspelled role saves fine and grants nothing.
    function confirmNewRoles() {
      var warnings = [];
      $applications.find('.application-user').each(function() {
        var $row = $(this);
        var app = $row.find('.application-user__name').text();
        var inUse = $row.find('input:checkbox').map(function() { return this.value; }).get();
        $row.find('.other-roles').val().split(',').map($.trim).filter(Boolean).forEach(function(role) {
          if (inUse.indexOf(role) !== -1) { return; }
          var similar = inUse.filter(function(known) { return looseRole(known) === looseRole(role); });
          warnings.push('Nobody has the role "' + role + '" on ' + app + ' yet.' +
            (similar.length ? ' Did you mean "' + similar.join('" or "') + '"?' : ''));
        });
      });
      return warnings.length === 0 || window.confirm(
        warnings.join('\n') + '\n\nA role only works if the app uses exactly the same name. Save it anyway?'
      );
    }

    function refreshApplications() {
      var id = $applicationSelect.val();
      var alreadyAdded = $applications.find('.application-user').filter(function() {
        return this.getAttribute('data-app-id') === id;
      }).length > 0;
      $addApplication.prop('disabled', !id || alreadyAdded);
      $applications.toggleClass('hidden', $applications.find('.application-user').length === 0);
      refreshSaveBar();
    }

    $applicationSelect.on('change', refreshApplications);

    $addApplication.on('click', function() {
      var template = document.getElementById('application-row-template-' + $applicationSelect.val());
      var row = template.content.firstElementChild.cloneNode(true);
      $(row).find('input').each(function() {
        this.name = this.name.replace('INDEX', nextApplicationIndex);
      });
      nextApplicationIndex += 1;
      $applications.find('tbody').append(row);
      $applicationSelect.val('');
      refreshApplications();
      $(row).find('input:not([type="hidden"])').first().trigger('focus');
    });

    $applications.on('click', '.remove-application', function() {
      var $row = $(this).closest('.application-user');
      var name = $row.find('.application-user__name').text();
      if (!window.confirm('Remove "' + name + '" from this user? It is removed when you save the page.')) { return; }
      $row.remove();
      refreshApplications();
      $applicationSelect.trigger('focus');
    });

    $('.verify-email').on('ajax:complete', function(event, xhr) {
      var $email = $(this).closest('.admin-email');
      if (xhr.status === 200 && xhr.responseText === '(Confirmed)') {
        $email.find('.admin-email__status')
          .removeClass('label-warning').addClass('label-success').text('Confirmed');
        $email.find('.admin-email__confirmation').remove();
      } else {
        $email.find('.admin-email__error').text('Could not confirm this address. Reload the page and try again.');
      }
    });

    $('.copy-value').on('click', function() {
      var button = this;
      if (!navigator.clipboard) { return; }
      navigator.clipboard.writeText(button.getAttribute('data-copy')).then(function() {
        button.textContent = 'Copied';
        setTimeout(function() { button.textContent = 'Copy'; }, 2000);
      });
    });

    refreshApplications();
  });
})();
