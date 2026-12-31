// School-name autocomplete combobox backed by GET /i/schools.
//
// Markup contract: attach() is given a container element holding one text
// input (the visible school name field) and one hidden input (the school id).
// Picking a suggestion fills the text input with the canonical school name and
// sets the hidden id; any subsequent edit clears the hidden id. The last row
// always offers using the typed text as-is (free text => hidden id stays empty).
// The container may set data-use-as-entered-label, with "{school}" as the
// placeholder for the typed text.
//
// With data-email-input (a selector), schools matching that email's domain are
// suggested until the visitor touches the field: a lone match is filled in,
// several are listed while the field is empty. data-prefilled-note and
// data-from-email-note are the messages shown under the input in each case.
//
// Setting the text input's value fires no input event, so the container fires
// school-autocomplete:selected when a school is filled in or picked.
(function() {
  'use strict';

  var DEFAULT_ENDPOINT = '/i/schools';
  var DEBOUNCE_MS = 300;
  var MIN_QUERY_LENGTH = 2;
  var instanceCount = 0;

  // Takes a selector or the element: the profile page's inline editor builds
  // its form on the fly, so it has no selector that singles it out.
  function attach(containerOrSelector) {
    var container = typeof containerOrSelector === 'string' ?
      document.querySelector(containerOrSelector) : containerOrSelector;
    if (!container) { return; }

    // A second attach on a live container silently doubles the listbox and every
    // listener, and nothing in the markup contract stops a caller doing it --
    // the profile editor calls attach() from an x-editable render(), which runs
    // on every show.
    if (container.getAttribute('data-school-autocomplete-attached')) { return; }
    container.setAttribute('data-school-autocomplete-attached', 'true');

    var input = container.querySelector('input[type="text"]');
    var hiddenId = container.querySelector('input[type="hidden"]');
    var useAsEnteredLabel =
      container.getAttribute('data-use-as-entered-label') || 'Use "{school}"';
    // Rails' path helper supplies it, so the Cloudfront /accounts prefix survives.
    var endpoint = container.getAttribute('data-endpoint') || DEFAULT_ENDPOINT;

    var listbox = document.createElement('ul');
    listbox.className = 'school-autocomplete-results';
    listbox.id = (input.id || 'school-autocomplete-' + (++instanceCount)) + '-results';
    listbox.setAttribute('role', 'listbox');
    listbox.hidden = true;
    container.appendChild(listbox);

    var note = document.createElement('div');
    note.className = 'school-autocomplete-note';
    note.id = listbox.id + '-note';
    note.setAttribute('aria-live', 'polite');
    container.insertBefore(note, listbox);
    input.setAttribute('aria-describedby',
      [input.getAttribute('aria-describedby'), note.id].filter(Boolean).join(' '));

    input.setAttribute('role', 'combobox');
    input.setAttribute('aria-autocomplete', 'list');
    input.setAttribute('aria-expanded', 'false');
    input.setAttribute('aria-controls', listbox.id);
    input.setAttribute('autocomplete', 'off');

    var state = {
      schools: [], query: '', activeIndex: -1, abortController: null,
      suggested: [], prefilledName: '', isTouched: input.value !== ''
    };

    var debouncedFetch = _.debounce(fetchSchools, DEBOUNCE_MS);

    input.addEventListener('input', function() {
      hiddenId.value = '';
      touch();
      var query = input.value.trim();
      if (query.length < MIN_QUERY_LENGTH) {
        close();
        offerSuggested();
        return;
      }
      debouncedFetch(query);
    });

    input.addEventListener('focus', offerSuggested);

    var emailSelector = container.getAttribute('data-email-input');
    var emailInput = emailSelector && document.querySelector(emailSelector);
    if (emailInput) {
      emailInput.addEventListener('change', suggestFromEmail);
      suggestFromEmail();
    }

    input.addEventListener('keydown', function(event) {
      if (listbox.hidden) { return; }

      if (event.key === 'ArrowDown') {
        event.preventDefault();
        setActive(Math.min(state.activeIndex + 1, listbox.children.length - 1));
      } else if (event.key === 'ArrowUp') {
        event.preventDefault();
        setActive(state.activeIndex <= 0 ? -1 : state.activeIndex - 1);
      } else if (event.key === 'Enter') {
        if (state.activeIndex >= 0) {
          event.preventDefault();
          selectIndex(state.activeIndex);
        }
      } else if (event.key === 'Escape') {
        close();
      }
    });

    // Free text is a valid end state: leaving the field just closes the list.
    input.addEventListener('blur', function() {
      // Delay so a mousedown selection on an option wins over the blur.
      setTimeout(function() {
        if (document.activeElement === input) { return; }
        close();
        if (input.value === '') { note.textContent = ''; }
      }, 150);
    });

    function touch() {
      state.isTouched = true;
      note.textContent = '';
    }

    function emailDomain() {
      var parts = emailInput.value.trim().toLowerCase().split('@');
      return parts.length === 2 && parts[1].indexOf('.') > 0 ? parts[1] : '';
    }

    function suggestFromEmail() {
      var domain = emailDomain();
      if (domain === state.domain) { return; }
      state.domain = domain;
      suggest([]);
      if (!domain) { return; }

      fetch(endpoint + '?domain=' + encodeURIComponent(domain))
        .then(function(response) { return response.ok ? response.json() : []; })
        .catch(function() { return []; })
        .then(function(schools) {
          if (domain === state.domain) { suggest(schools); }
        });
    }

    function suggest(schools) {
      state.suggested = schools;
      // The browser can restore an earlier answer without an input event.
      if (!state.isTouched && input.value === state.prefilledName) {
        prefill(schools.length === 1 ? schools[0] : null);
      }
      offerSuggested();
    }

    function prefill(school) {
      state.prefilledName = input.value = school ? school.name : '';
      hiddenId.value = school ? school.id : '';
      note.textContent = school ? container.getAttribute('data-prefilled-note') : '';
      close();
      if (school) { notifySelected(); }
    }

    function notifySelected() {
      container.dispatchEvent(new CustomEvent('school-autocomplete:selected', { bubbles: true }));
    }

    function offerSuggested() {
      if (input.value !== '' || document.activeElement !== input || !state.suggested.length) {
        return;
      }
      note.textContent = container.getAttribute('data-from-email-note');
      render(state.suggested, '');
    }

    function fetchSchools(query) {
      if (state.abortController) { state.abortController.abort(); }
      state.abortController = new AbortController();

      fetch(endpoint + '?q=' + encodeURIComponent(query), {
        signal: state.abortController.signal
      })
        .then(function(response) { return response.ok ? response.json() : []; })
        .then(function(schools) { render(schools, query); })
        .catch(function(error) {
          // Degrade to free text: on failure show only the use-as-entered row.
          if (error.name !== 'AbortError') { render([], query); }
        });
    }

    function render(schools, query) {
      // Ignore stale responses (field cleared, edited, or no longer focused).
      if (input.value.trim() !== query || document.activeElement !== input) {
        return;
      }

      state.schools = schools;
      state.query = query;
      state.activeIndex = -1;
      listbox.innerHTML = '';

      schools.forEach(function(school, index) {
        var li = buildOption(index);

        var name = document.createElement('span');
        name.className = 'school-autocomplete-name';
        name.textContent = school.name;
        li.appendChild(name);

        var location = [school.city, school.state].filter(Boolean).join(', ');
        if (location) {
          var locationEl = document.createElement('span');
          locationEl.className = 'school-autocomplete-location';
          locationEl.textContent = location;
          li.appendChild(locationEl);
        }

        listbox.appendChild(li);
      });

      if (query) {
        var footer = buildOption(schools.length);
        footer.className += ' school-autocomplete-use-as-entered';
        footer.textContent = useAsEnteredLabel.replace('{school}', query);
        listbox.appendChild(footer);
      }

      listbox.hidden = false;
      input.setAttribute('aria-expanded', 'true');
    }

    function buildOption(index) {
      var li = document.createElement('li');
      li.id = listbox.id + '-option-' + index;
      li.setAttribute('role', 'option');
      li.setAttribute('aria-selected', 'false');
      // mousedown (not click) so selection beats the input's blur handler.
      li.addEventListener('mousedown', function(event) {
        event.preventDefault();
        selectIndex(index);
      });
      li.addEventListener('mousemove', function() { setActive(index); });
      return li;
    }

    function setActive(index) {
      state.activeIndex = index;
      var options = listbox.children;
      for (var i = 0; i < options.length; i++) {
        options[i].classList.toggle('active', i === index);
        options[i].setAttribute('aria-selected', i === index ? 'true' : 'false');
      }
      if (index >= 0 && options[index]) {
        input.setAttribute('aria-activedescendant', options[index].id);
        options[index].scrollIntoView({ block: 'nearest' });
      } else {
        input.removeAttribute('aria-activedescendant');
      }
    }

    function selectIndex(index) {
      touch();
      var school = state.schools[index];
      if (school) {
        input.value = school.name;
        hiddenId.value = school.id;
        notifySelected();
      } else {
        // The use-as-entered row: keep the typed text, no school link.
        hiddenId.value = '';
      }
      close();
    }

    function close() {
      listbox.hidden = true;
      listbox.innerHTML = '';
      state.schools = [];
      state.activeIndex = -1;
      input.setAttribute('aria-expanded', 'false');
      input.removeAttribute('aria-activedescendant');
    }
  }

  window.OxSchoolAutocomplete = { attach: attach };
})();
