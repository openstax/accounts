(function() {
  // Set by the trigger that opened the modal, applied once the reset in show.bs.modal has run.
  var preselectedBook = '';

  function showReportAdoptionModal(event) {
    event.preventDefault();
    var $modal = $('#reportAdoptionModal');
    preselectedBook = event.currentTarget.getAttribute('data-report-adoption-book') || '';

    if ($modal.length) {
      $modal.modal('show');
    }
  }

  function getBookRowTemplateHtml() {
    var template = document.getElementById('report-adoption-book-template');
    // Rows keep the template's __INDEX__ placeholder until renumberRows()
    // assigns an index from their position, so removing a row can never
    // leave two rows sharing one index.
    return template ? template.innerHTML.trim() : '';
  }

  function addBookRow() {
    var templateHtml = getBookRowTemplateHtml();

    if (!templateHtml) {
      return;
    }

    var $row = $(templateHtml);
    $row.find('select').val('');
    $row.find('input[type="number"]').val('');
    resetHowUsing($row);
    $('[data-report-adoption-books]').append($row);
    applyDefaultSchoolYear($row);
    renumberRows();
    updateRemoveButtons();
    updateSummaryMetrics();
  }

  function handleAddBookClick(event) {
    event.preventDefault();
    addBookRow();
  }

  function handleRemoveBookClick(event) {
    event.preventDefault();
    var $row = $(event.currentTarget).closest('[data-report-adoption-row]');
    var $rows = $('[data-report-adoption-row]');

    if ($rows.length <= 1) {
      $row.find('select').val('');
      $row.find('input[type="number"]').val('');
      resetHowUsing($row);
      applyStudentLimit($row);
      updateSummaryMetrics();
      return;
    }

    $row.remove();
    renumberRows();
    updateRemoveButtons();
    updateSummaryMetrics();
  }

  function updateRemoveButtons() {
    var $rows = $('[data-report-adoption-row]');
    var hideButtons = $rows.length <= 1;

    $rows.each(function(_, row) {
      var $button = $(row).find('[data-report-adoption-remove]');
      $button.toggleClass('is-hidden', hideButtons);
    });
  }

  function resetBookRows() {
    var $container = $('[data-report-adoption-books]');

    if (!$container.length) {
      return;
    }

    var $rows = $container.find('[data-report-adoption-row]');
    $rows.slice(1).remove();
    $rows = $container.find('[data-report-adoption-row]');
    $rows.find('select').val('');
    $rows.find('input[type="number"]').val('');
    $rows.each(function(_, row) {
      resetHowUsing($(row));
      applyStudentLimit($(row));
    });
    applyDefaultSchoolYear($rows.first());
    renumberRows();
    updateRemoveButtons();
    updateSummaryMetrics();
  }

  function resetHowUsing($row) {
    var $howUsing = $row.find('[data-report-adoption-how-using]');
    $howUsing.prop('selectedIndex', 0).removeData('touched');
  }

  // Prefill what the user said about this book last time, until they pick a value themselves.
  function prefillHowUsing(event) {
    var $row = $(event.currentTarget).closest('[data-report-adoption-row]');
    var $howUsing = $row.find('[data-report-adoption-how-using]');
    var prefill = $('#report-adoption-form').data('how-using-prefill') || {};
    var value = prefill[event.currentTarget.value];

    if ($howUsing.data('touched') || !value) {
      return;
    }

    $howUsing.val(value);
  }

  // A count already on file above the usual limit has to stay valid for that book.
  function applyStudentLimit($row) {
    var $form = $('#report-adoption-form');
    var limits = $form.data('student-limits') || {};
    var book = $row.find('select[name$="[name]"]').val();

    $row.find('[data-report-adoption-students]').attr('max', limits[book] || $form.data('max-students'));
  }

  function getCurrentSchoolYear() {
    var $form = $('#report-adoption-form');
    return $form.data('current-school-year');
  }

  function applyDefaultSchoolYear($row) {
    if (!$row || !$row.length) {
      return;
    }

    var defaultYear = getCurrentSchoolYear();

    if (!defaultYear) {
      return;
    }

    $row.find('[data-report-adoption-school-year]').val(defaultYear);
  }

  function formatNumber(value) {
    if (Number.isNaN(value)) {
      return '—';
    }
    return value.toLocaleString ? value.toLocaleString() : String(value);
  }

  function updateTotalStudents() {
    var inputs = $('[data-report-adoption-students]');
    if (!inputs.length) {
      return;
    }

    var total = 0;
    var hasValue = false;

    inputs.each(function(_, input) {
      var numeric = parseInt(input.value, 10);
      if (!Number.isNaN(numeric)) {
        total += numeric;
        hasValue = true;
      }
    });

    var text = hasValue ? formatNumber(total) + ' students' : '—';
    $('[data-report-adoption-summary-value]').text(text);
    return hasValue ? total : null;
  }

  function updateBookCount() {
    var selects = $('[data-report-adoption-row] select[name$="[name]"]');
    var count = 0;

    selects.each(function(_, select) {
      if (select.value && select.value.trim().length > 0) {
        count += 1;
      }
    });

    var display = count > 0 ? count : '—';
    $('[data-report-adoption-summary-subtext]').text('Across ' + display + ' books');
  }

  function updateSummaryMetrics() {
    updateTotalStudents();
    updateBookCount();
  }

  function renumberRows() {
    var $rows = $('[data-report-adoption-row]');
    $rows.each(function(index, row) {
      var $label = $(row).find('[data-report-adoption-row-label]');
      if ($label.length) {
        $label.text('Book ' + (index + 1));
      }

      $(row).find('[name]').each(function(_, field) {
        field.name = field.name.replace(/^books\[[^\]]*\]/, 'books[' + index + ']');
      });
    });
  }

  $(document).on('click', '[data-report-adoption-trigger]', showReportAdoptionModal);
  $(document).on('click', '[data-report-adoption-add]', handleAddBookClick);
  $(document).on('click', '[data-report-adoption-remove]', handleRemoveBookClick);

  $(document).on('input', '[data-report-adoption-students]', updateSummaryMetrics);
  $(document).on('change', '[data-report-adoption-row] select[name$="[name]"]', updateSummaryMetrics);
  $(document).on('change', '[data-report-adoption-row] select[name$="[name]"]', prefillHowUsing);
  $(document).on('change', '[data-report-adoption-row] select[name$="[name]"]', function(event) {
    applyStudentLimit($(event.currentTarget).closest('[data-report-adoption-row]'));
  });
  $(document).on('change', '[data-report-adoption-how-using]', function() {
    $(this).data('touched', true);
  });

  // Submission is a plain form POST handled by Account::AdoptionReportsController;
  // the browser follows the redirect back to the page that opened the modal.

  $(document).on('show.bs.modal', '#reportAdoptionModal', function() {
    var form = document.getElementById('report-adoption-form');

    if (form) {
      form.reset();
    }

    resetBookRows();
    renumberRows();
    updateSummaryMetrics();

    if (preselectedBook) {
      // The change event runs the how-using prefill and the summary update.
      $('[data-report-adoption-row]').first().find('select[name$="[name]"]').val(preselectedBook).trigger('change');
    }
    preselectedBook = '';
  });

  // initialize on load
  renumberRows();
  updateSummaryMetrics();
})();
