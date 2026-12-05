defmodule JapaneseWeb.LexiconPanel do
  @moduledoc """
  The in-app dictionary: a side panel (a bottom sheet on phones) showing
  jpdbalt results (see `Japanese.Lexicon`), on the story page.

  Opened by the `LexiconPanel` hook in `app.js`, which forwards the story
  page's lookups (D, the JPDB button, Recent) as a `"lookup"` event. Every
  link inside the panel opens another view in place: a word's kanji, a
  kanji's components, the kanji containing it, its words filtered by one of
  its readings, and so on. The views are kept as a stack, so Back (or
  Backspace) returns to the previous one; closing (×, Esc) drops them all.

  Calls to jpdbalt are synchronous: it answers in milliseconds, and fails
  at once when it isn't running.

  With `Japanese.Lexicon.Editor` on, a kanji card has an Edit button for its
  own keyword. Nothing in the browser is trusted for it: each step checks,
  in this process, that the unlock is still live, that the card being
  edited is still the one shown (the `nonce` names the edit), and takes the
  glyph from that card, never from the event.
  """
  use JapaneseWeb, :live_component

  alias Japanese.Lexicon
  alias Japanese.Lexicon.Editor

  # Views kept for Back.
  @max_depth 30
  # Rows shown from a long list (an English search can match hundreds).
  @max_rows 50

  @impl Phoenix.LiveComponent
  def mount(socket) do
    {:ok, assign(socket, views: [], next_key: 1, editor: nil, unlocked_until: nil)}
  end

  @impl Phoenix.LiveComponent
  def handle_event("lookup", %{"q" => q}, socket) when is_binary(q),
    do: {:noreply, open(socket, {:lookup, q})}

  def handle_event("search", %{"q" => q}, socket) when is_binary(q) do
    if String.trim(q) == "", do: {:noreply, socket}, else: {:noreply, open(socket, {:lookup, q})}
  end

  def handle_event("entry", params, socket),
    do: {:noreply, open(socket, {:entry, id(params), false})}

  def handle_event("entry_words", params, socket) do
    id = id(params)
    {:noreply, open(socket, {:entry, id, true}, carried_display_form(socket, id))}
  end

  def handle_event("kanji", %{"char" => char} = params, socket),
    do: {:noreply, open(socket, {:kanji, char, params["kana"]})}

  def handle_event("used_in", %{"char" => char}, socket),
    do: {:noreply, open(socket, {:used_in, char})}

  def handle_event("back", _params, socket) do
    case socket.assigns.views do
      [_current | [previous | rest]] ->
        {:noreply, assign(socket, views: [fresh(previous) | rest], editor: nil)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("close", _params, socket),
    do: {:noreply, assign(socket, views: [], editor: nil)}

  # Keyword editing (see the moduledoc). Anything that doesn't fit the edit
  # in progress is ignored.

  def handle_event("keyword_" <> _, params, socket) when not is_map(params),
    do: {:noreply, socket}

  def handle_event("keyword_edit", _params, socket) do
    with true <- Editor.enabled?(),
         {:ok, key, _glyph} <- editable_card(socket) do
      editor = %{
        key: key,
        nonce: nonce(),
        stage: :unlock,
        label: nil,
        draft: nil,
        error: nil,
        attempt: 0
      }

      socket = assign(socket, :editor, editor)
      {:noreply, if(unlocked?(socket), do: start_editing(socket), else: socket)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("keyword_unlock", params, socket) do
    with {:ok, %{stage: :unlock} = editor, _glyph} <- current_edit(socket, params) do
      if Editor.unlock?(params["unlock"]) do
        socket
        |> assign(:unlocked_until, now() + Editor.grant_ms())
        |> start_editing()
        |> then(&{:noreply, &1})
      else
        editor = %{editor | error: "Couldn't unlock.", attempt: editor.attempt + 1}
        {:noreply, assign(socket, :editor, editor)}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("keyword_save", %{"label" => label} = params, socket) when is_binary(label) do
    with {:ok, %{stage: :edit}, glyph} <- current_edit(socket, params),
         {:ok, socket} <- still_unlocked(socket) do
      socket = assign(socket, :editor, %{socket.assigns.editor | draft: label})
      label = String.trim(label)

      if valid_label?(label) do
        {:noreply, keyword_changed(socket, Lexicon.put_keyword(glyph, label))}
      else
        {:noreply, edit_error(socket, "Couldn't save that keyword.")}
      end
    else
      {:locked, socket} -> {:noreply, socket}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("keyword_reset", params, socket) do
    with {:ok, %{stage: :edit}, glyph} <- current_edit(socket, params),
         {:ok, socket} <- still_unlocked(socket) do
      {:noreply, keyword_changed(socket, Lexicon.reset_keyword(glyph))}
    else
      {:locked, socket} -> {:noreply, socket}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("keyword_cancel", _params, socket),
    do: {:noreply, assign(socket, :editor, nil)}

  def handle_event("keyword_" <> _, _params, socket), do: {:noreply, socket}

  defp open(socket, request) do
    open(socket, request, nil)
  end

  # `display_form`: one to keep from the view this opens from (see
  # carried_display_form/2), for a result that comes without it.
  defp open(socket, request, display_form) do
    view = %{
      key: socket.assigns.next_key,
      request: request,
      result: run(request, display_form),
      display_form: display_form,
      stale: false
    }

    socket
    |> assign(:views, Enum.take([view | socket.assigns.views], @max_depth))
    |> assign(:next_key, socket.assigns.next_key + 1)
    |> assign(:editor, nil)
  end

  # A view whose keywords may have changed since it was shown, run again.
  defp fresh(%{stale: true} = view),
    do: %{view | result: run(view.request, view.display_form), stale: false}

  defp fresh(view), do: view

  # The kanji card shown now, if it can be edited: its view key and glyph.
  defp editable_card(socket) do
    case socket.assigns.views do
      [%{key: key, result: {:ok, %{"kind" => "kanji", "character" => glyph}}} | _]
      when is_binary(glyph) and glyph != "" ->
        {:ok, key, glyph}

      _ ->
        :error
    end
  end

  # The edit in progress, if `params` names it and it is still of the card
  # shown now.
  defp current_edit(socket, params) do
    with true <- Editor.enabled?(),
         %{nonce: nonce, key: key} = editor <- socket.assigns.editor,
         sent when is_binary(sent) <- params["nonce"],
         true <- Plug.Crypto.secure_compare(sent, nonce),
         {:ok, ^key, glyph} <- editable_card(socket) do
      {:ok, editor, glyph}
    else
      _ -> :error
    end
  end

  defp still_unlocked(socket) do
    if unlocked?(socket) do
      {:ok, socket}
    else
      editor = %{socket.assigns.editor | stage: :unlock, error: "Unlock again.", label: nil}
      {:locked, assign(socket, editor: editor, unlocked_until: nil)}
    end
  end

  defp unlocked?(socket) do
    until = socket.assigns.unlocked_until
    is_integer(until) and now() < until
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp nonce, do: Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

  defp start_editing(socket) do
    {:ok, _key, glyph} = editable_card(socket)
    editor = %{socket.assigns.editor | stage: :edit, error: nil}

    case Lexicon.get_keyword(glyph) do
      {:ok, label} -> assign(socket, :editor, %{editor | label: label})
      {:error, _} -> assign(socket, :editor, %{editor | error: "Couldn't load the keyword."})
    end
  end

  defp edit_error(socket, message),
    do: assign(socket, :editor, %{socket.assigns.editor | error: message})

  # Saved or reset: this card again, and the history when Back reaches it.
  defp keyword_changed(socket, {:ok, _label}) do
    [current | previous] = socket.assigns.views
    current = %{current | result: run(current.request, current.display_form)}
    previous = Enum.map(previous, &%{&1 | stale: true})
    assign(socket, views: [current | previous], editor: nil)
  end

  defp keyword_changed(socket, {:error, _}),
    do: edit_error(socket, "Couldn't save the keyword.")

  # What jpdbalt takes: ≤512 bytes of text, without control characters.
  defp valid_label?(label) do
    label != "" and byte_size(label) <= 512 and String.valid?(label) and
      not Regex.match?(~r/\p{Cc}/u, label)
  end

  defp run(request, nil), do: run(request)

  defp run({:entry, %{} = id, _} = request, display_form) do
    case run(request) do
      {:ok, %{"kind" => "entry", "id" => result_id} = result} ->
        if same_word?(result_id, id),
          do: {:ok, Map.put_new(result, "display_form", display_form)},
          else: {:ok, result}

      other ->
        other
    end
  end

  # The form a word was looked up in (e.g. kana for a word usually written
  # in kanji) comes only with that lookup, never from /v1/entry. Opening the
  # same word's vocabulary from it keeps it, taken from the server-side view
  # being shown, never from the browser.
  defp carried_display_form(socket, id) do
    case socket.assigns.views do
      [%{result: {:ok, %{"kind" => "entry", "id" => shown} = result}} | _] ->
        if same_word?(shown, id), do: display_form(result)

      _ ->
        nil
    end
  end

  # Event ids carry the seq as a string.
  defp same_word?(%{} = a, %{} = b) do
    Enum.all?(~w(seq spelling reading), &(to_string(a[&1]) == to_string(b[&1])))
  end

  defp run({:lookup, q}), do: Lexicon.lookup(q, [])
  defp run({:entry, id, vocabulary}), do: Lexicon.entry(id, vocabulary: vocabulary)

  defp run({:kanji, char, nil}), do: Lexicon.lookup(char, mode: :kanji)

  defp run({:kanji, char, kana}),
    do: Lexicon.lookup(char, mode: :kanji, kanji_reading: kana)

  defp run({:used_in, char}), do: Lexicon.lookup(char, mode: :used_in_kanji)

  defp id(%{"seq" => seq, "spelling" => spelling, "reading" => reading}),
    do: %{"seq" => seq, "spelling" => spelling, "reading" => reading}

  @impl Phoenix.LiveComponent
  def render(assigns) do
    assigns =
      assign(assigns,
        current: List.first(assigns.views),
        depth: length(assigns.views)
      )

    ~H"""
    <div
      id={@id}
      phx-hook="LexiconPanel"
      phx-target={@myself}
      data-lexicon-open={@current != nil}
      data-view={@current && @current.key}
      data-depth={@depth}
      role="dialog"
      aria-label="Dictionary"
      class={[
        "fixed z-40 flex flex-col bg-white dark:bg-zinc-900 shadow-2xl ring-1 ring-zinc-900/10 dark:ring-zinc-700",
        "inset-x-0 bottom-0 h-[60vh] rounded-t-2xl",
        "md:inset-x-auto md:right-0 md:top-0 md:h-full md:w-[26rem] md:rounded-none",
        @current == nil && "hidden"
      ]}
    >
      <%!-- The toolbar: under the views on a phone, where a thumb reaches it
           (clear of the home indicator), above them on a desktop. Only its
           visual order moves, so it is still first for focus. --%>
      <div class={[
        "order-last flex items-center gap-2 border-t border-zinc-200 dark:border-zinc-700 px-3 pt-2",
        "pb-[calc(0.5rem+env(safe-area-inset-bottom))]",
        "md:order-none md:border-t-0 md:border-b md:pb-2"
      ]}>
        <button
          type="button"
          phx-click="back"
          phx-target={@myself}
          disabled={@depth < 2}
          title="Back (Backspace)"
          aria-label="Back"
          class="rounded-lg p-2 text-zinc-600 dark:text-zinc-300 hover:bg-zinc-100 dark:hover:bg-zinc-800 disabled:opacity-25"
        >
          <.icon name="hero-arrow-left" class="h-5 w-5" />
        </button>
        <form phx-submit="search" phx-target={@myself} class="flex-1">
          <input
            type="text"
            name="q"
            value=""
            autocomplete="off"
            placeholder="Word, romaji or English…"
            class="w-full rounded-lg border border-zinc-300 dark:border-zinc-600 bg-white dark:bg-zinc-800 px-3 py-1.5 text-sm text-zinc-900 dark:text-zinc-100 focus:outline-none focus:ring-2 focus:ring-blue-400"
          />
        </form>
        <button
          type="button"
          phx-click="close"
          phx-target={@myself}
          title="Close (Esc)"
          aria-label="Close"
          class="rounded-lg p-2 text-zinc-600 dark:text-zinc-300 hover:bg-zinc-100 dark:hover:bg-zinc-800"
        >
          <.icon name="hero-x-mark" class="h-5 w-5" />
        </button>
      </div>
      <div
        id={"#{@id}-body"}
        class="flex-1 overflow-y-auto px-5 py-4 text-zinc-800 dark:text-zinc-200"
      >
        <.view
          :if={@current}
          view={@current}
          editor={@editor}
          editable={Editor.enabled?()}
          target={@myself}
        />
      </div>
    </div>
    """
  end

  # One view: a result, by kind, or an error.
  defp view(%{view: %{result: {:ok, %{"kind" => kind} = result}}} = assigns) do
    assigns = assign(assigns, result: result, request: assigns.view.request)

    case kind do
      "shortlist" ->
        ~H"<.shortlist result={@result} request={@request} target={@target} />"

      "entry" ->
        ~H"<.entry result={@result} request={@request} target={@target} />"

      "kanji" ->
        ~H"<.kanji result={@result} editor={@editor} editable={@editable} target={@target} />"

      "used_in_kanji" ->
        ~H"<.used_in result={@result} target={@target} />"
    end
  end

  defp view(%{view: %{result: {:error, reason}, request: request}} = assigns) do
    assigns = assign(assigns, message: error_message(reason, request), q: query(request))

    ~H"""
    <p class="text-sm text-zinc-600 dark:text-zinc-400">{@message}</p>
    <.jpdb_link :if={@q} q={@q} class="mt-4" />
    """
  end

  defp shortlist(assigns) do
    groups = assigns.result["groups"]
    assigns = assign(assigns, groups: Enum.take(groups, @max_rows), total: length(groups))

    ~H"""
    <p class="mb-3 text-xs text-zinc-500 dark:text-zinc-400">
      <%= if @result["matched_by"] == "meaning" do %>
        English matches for “{query(@request)}”
      <% else %>
        {@total} words for {query(@request)}
      <% end %>
      <span :if={@total > length(@groups)}>(first {length(@groups)})</span>
    </p>
    <ul class="divide-y divide-zinc-100 dark:divide-zinc-800">
      <li :for={group <- @groups} class="py-2">
        <.word_button id={group["id"]} target={@target} class="w-full text-left">
          <div class="flex items-baseline gap-2">
            <span class="font-serif text-xl">{group["id"]["spelling"]}</span>
            <span
              :if={group["id"]["reading"] != group["id"]["spelling"]}
              class="text-sm text-zinc-500 dark:text-zinc-400"
            >
              {group["id"]["reading"]}
            </span>
            <.rank rank={group["rank"]} class="ml-auto" />
          </div>
          <div class="text-sm">{group["gloss"]}</div>
          <.inflection inflection={group["inflection"]} />
        </.word_button>
        <div :if={group["alternates"] != []} class="mt-1 flex flex-wrap gap-x-3 text-xs">
          <span class="text-zinc-400">also</span>
          <.word_button
            :for={alt <- group["alternates"]}
            id={alt["id"]}
            target={@target}
            class="font-serif text-sm text-blue-700 dark:text-blue-400 hover:underline"
          >
            {alt["id"]["spelling"]}
          </.word_button>
        </div>
      </li>
    </ul>
    """
  end

  defp entry(assigns) do
    spelling = assigns.result["id"]["spelling"]

    assigns =
      assign(assigns,
        spelling: spelling,
        reading: assigns.result["id"]["reading"],
        kanji: kanji_in(spelling),
        keywords: kanji_keywords(assigns.result),
        parts: composed_of(assigns.result),
        shares: assigns.result["spelling_shares"] || [],
        display_form: display_form(assigns.result)
      )

    ~H"""
    <div :if={@display_form} class="flex items-start gap-3">
      <div class="font-serif text-4xl leading-relaxed">{@display_form["spelling"]}</div>
      <.rank rank={@display_form["rank"]} class="ml-auto mt-3" />
    </div>
    <div :if={!@display_form} class="flex items-start gap-3">
      <div>
        <div class="font-serif text-4xl leading-relaxed">
          <.ruby ruby={@result["ruby"]} text={@spelling} />
        </div>
        <div
          :if={@result["ruby"] == nil and @reading != @spelling}
          class="text-zinc-500 dark:text-zinc-400"
        >
          {@reading}
        </div>
      </div>
      <.rank rank={@result["rank"]} class="ml-auto mt-3" />
    </div>
    <.inflection inflection={@result["inflection"]} query={query(@request)} />

    <ol class="mt-4 space-y-2">
      <li :for={sense <- @result["senses"]} class="flex gap-2">
        <span class="text-zinc-400">{sense["no"]}.</span>
        <div>
          <span>{Enum.join(sense["glosses"], "; ")}</span>
          <span
            :for={tag <- sense["tags"]}
            class="ml-1 rounded bg-zinc-100 dark:bg-zinc-800 px-1 text-xs text-zinc-500 dark:text-zinc-400"
          >
            {tag}
          </span>
        </div>
      </li>
    </ol>

    <.section :if={@parts != []} title="Composed of">
      <.word_list words={@parts} target={@target} />
    </.section>

    <.section :if={@kanji != []} title="Kanji">
      <div class="flex flex-wrap gap-2">
        <.kanji_button
          :for={char <- @kanji}
          char={char}
          keyword={keyword(@keywords, char)}
          target={@target}
        />
      </div>
    </.section>

    <.section :if={length(@shares) > 1} title="Spellings">
      <div class="flex flex-wrap gap-x-4 gap-y-1">
        <span :for={share <- @shares}>
          <%= if share["id"] && share["id"]["spelling"] != @spelling do %>
            <.word_button
              id={share["id"]}
              target={@target}
              class="font-serif text-blue-700 dark:text-blue-400 hover:underline"
            >
              {share["spelling"]}
            </.word_button>
          <% else %>
            <span class="font-serif">{share["spelling"]}</span>
          <% end %>
          <%!-- null for a spelling jpdbalt has no corpus count for --%>
          <span :if={is_number(share["percent"])} class="text-xs text-zinc-500 dark:text-zinc-400">
            {round(share["percent"])}%
          </span>
        </span>
      </div>
    </.section>

    <%= if @result["vocabulary"] do %>
      <.section title={"Words containing #{@spelling}"}>
        <p :if={@result["vocabulary"] == []} class="text-sm text-zinc-500">None.</p>
        <.word_list words={@result["vocabulary"]} highlight={@spelling} target={@target} />
      </.section>
    <% else %>
      <button
        type="button"
        phx-click="entry_words"
        phx-target={@target}
        phx-value-seq={@result["id"]["seq"]}
        phx-value-spelling={@spelling}
        phx-value-reading={@reading}
        class="mt-5 text-sm text-blue-700 dark:text-blue-400 hover:underline"
      >
        Words containing {@spelling} →
      </button>
    <% end %>

    <.jpdb_link q={@spelling} class="mt-6" />
    """
  end

  defp kanji(assigns) do
    char = assigns.result["character"]
    mix = assigns.result["reading_mix"] || %{"major" => [], "rare" => []}

    assigns =
      assign(assigns,
        char: char,
        mix: mix,
        filter: assigns.result["kanji_reading"],
        hosts: used_in_kanji(assigns.result)
      )

    ~H"""
    <div class="flex items-center gap-4">
      <div class="font-serif text-6xl">{@char}</div>
      <div>
        <div class="flex items-baseline gap-2">
          <span :if={@result["keyword"]} class="text-xl font-semibold">{@result["keyword"]}</span>
          <button
            :if={@editable and @editor == nil}
            id="keyword-edit"
            type="button"
            phx-click="keyword_edit"
            phx-target={@target}
            class="text-xs text-zinc-400 hover:text-zinc-600 hover:underline dark:hover:text-zinc-300"
          >
            Edit
          </button>
        </div>
        <div class="text-sm text-zinc-600 dark:text-zinc-400">
          {Enum.join(@result["meanings"], "; ")}
        </div>
      </div>
    </div>
    <.keyword_editor :if={@editor} editor={@editor} char={@char} target={@target} />

    <dl class="mt-4 grid grid-cols-[auto_1fr] gap-x-3 gap-y-1 text-sm">
      <dt :if={@result["onyomi"] != []} class="text-zinc-500 dark:text-zinc-400">On</dt>
      <dd :if={@result["onyomi"] != []} class="font-serif">{Enum.join(@result["onyomi"], "、")}</dd>
      <dt :if={@result["kunyomi"] != []} class="text-zinc-500 dark:text-zinc-400">Kun</dt>
      <dd :if={@result["kunyomi"] != []} class="font-serif">
        {Enum.join(@result["kunyomi"], "、")}
      </dd>
    </dl>
    <p class="mt-2 text-xs text-zinc-500 dark:text-zinc-400">{kanji_stats(@result)}</p>

    <.section :if={@mix["major"] != [] or @mix["rare"] != []} title="Readings">
      <div class="flex flex-wrap gap-2">
        <.reading_button
          :for={reading <- @mix["major"]}
          char={@char}
          kana={reading["kana"]}
          active={reading["kana"] == @filter}
          target={@target}
        >
          <span class="font-serif">{reading["kana"]}</span>
          <span class="text-xs opacity-70">{round(reading["share"] * 100)}%</span>
          <span :if={reading["example"]} class="font-serif text-xs opacity-70">
            {reading["example"]["spelling"]}
          </span>
        </.reading_button>
        <.reading_button
          :for={kana <- @mix["rare"]}
          char={@char}
          kana={kana}
          active={kana == @filter}
          target={@target}
          class="opacity-70"
        >
          <span class="font-serif">{kana}</span>
        </.reading_button>
      </div>
    </.section>

    <details :if={@result["components"] != []} id={"composed-of-#{@char}"} class="mt-5">
      <summary class="cursor-pointer text-sm text-blue-700 dark:text-blue-400">
        Composed of ({length(@result["components"])})
      </summary>
      <div class="mt-2 flex flex-wrap gap-2">
        <.kanji_button
          :for={part <- @result["components"]}
          char={part["element"]}
          meaning={part["meaning"]}
          target={@target}
        />
      </div>
    </details>

    <%= if @hosts do %>
      <details id={"used-in-kanji-#{@char}"} class="mt-3">
        <summary class="cursor-pointer text-sm text-blue-700 dark:text-blue-400">
          Used in kanji ({length(@hosts)})
        </summary>
        <p :if={@hosts == []} class="mt-2 text-sm text-zinc-500">None.</p>
        <.host_grid hosts={@hosts} target={@target} class="mt-2" />
      </details>
    <% else %>
      <button
        type="button"
        phx-click="used_in"
        phx-target={@target}
        phx-value-char={@char}
        class="mt-4 text-sm text-blue-700 dark:text-blue-400 hover:underline"
      >
        Kanji containing {@char} →
      </button>
    <% end %>

    <.section title={words_title(@char, @filter, @result)}>
      <button
        :if={@filter}
        type="button"
        phx-click="kanji"
        phx-target={@target}
        phx-value-char={@char}
        class="mb-2 text-xs text-blue-700 dark:text-blue-400 hover:underline"
      >
        Show all readings
      </button>
      <p :if={@result["vocabulary"] == []} class="text-sm text-zinc-500">None.</p>
      <.word_list words={@result["vocabulary"]} highlight={@char} target={@target} />
      <p
        :if={!@filter and @result["vocabulary_total"] > length(@result["vocabulary"])}
        class="mt-2 text-xs text-zinc-500 dark:text-zinc-400"
      >
        Top {length(@result["vocabulary"])} of {@result["vocabulary_total"]}. Pick a reading above to see every word with it.
      </p>
    </.section>

    <.jpdb_link q={@char} class="mt-6" />
    """
  end

  # The passphrase is only ever submitted: no phx-change, and the form is
  # replaced after each try, so nothing keeps it.
  defp keyword_editor(%{editor: %{stage: :unlock}} = assigns) do
    ~H"""
    <form
      id={"keyword-unlock-#{@editor.attempt}"}
      phx-submit="keyword_unlock"
      phx-target={@target}
      class="mt-3 flex flex-wrap items-center gap-2 text-sm"
    >
      <input type="hidden" name="nonce" value={@editor.nonce} />
      <input
        type="password"
        name="unlock"
        value=""
        autocomplete="off"
        aria-label="Passphrase"
        placeholder="Passphrase"
        class="min-w-0 flex-1 rounded-lg border border-zinc-300 dark:border-zinc-600 bg-white dark:bg-zinc-800 px-2 py-1"
      />
      <button
        type="submit"
        class="rounded-lg bg-zinc-900 px-3 py-1 text-white dark:bg-zinc-100 dark:text-zinc-900"
      >
        Unlock
      </button>
      <.cancel_edit target={@target} />
      <p :if={@editor.error} class="w-full text-amber-700 dark:text-amber-400">{@editor.error}</p>
    </form>
    """
  end

  defp keyword_editor(%{editor: %{stage: :edit}} = assigns) do
    ~H"""
    <form
      id={"keyword-form-#{@editor.nonce}"}
      phx-submit="keyword_save"
      phx-target={@target}
      class="mt-3 flex flex-wrap items-center gap-2 text-sm"
    >
      <input type="hidden" name="nonce" value={@editor.nonce} />
      <input
        type="text"
        name="label"
        value={@editor.draft || @editor.label}
        autocomplete="off"
        maxlength="512"
        aria-label={"Keyword for #{@char}"}
        placeholder={"Keyword for #{@char}"}
        class="min-w-0 flex-1 rounded-lg border border-zinc-300 dark:border-zinc-600 bg-white dark:bg-zinc-800 px-2 py-1"
      />
      <button
        type="submit"
        class="rounded-lg bg-zinc-900 px-3 py-1 text-white dark:bg-zinc-100 dark:text-zinc-900"
      >
        Save
      </button>
      <button
        :if={@editor.label}
        type="button"
        phx-click="keyword_reset"
        phx-value-nonce={@editor.nonce}
        phx-target={@target}
        class="rounded-lg px-2 py-1 text-zinc-600 hover:bg-zinc-100 dark:text-zinc-300 dark:hover:bg-zinc-800"
      >
        Reset
      </button>
      <.cancel_edit target={@target} />
      <p :if={@editor.error} class="w-full text-amber-700 dark:text-amber-400">{@editor.error}</p>
    </form>
    """
  end

  defp cancel_edit(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="keyword_cancel"
      phx-target={@target}
      class="rounded-lg px-2 py-1 text-zinc-600 hover:bg-zinc-100 dark:text-zinc-300 dark:hover:bg-zinc-800"
    >
      Cancel
    </button>
    """
  end

  defp used_in(assigns) do
    hosts = assigns.result["hosts"]
    assigns = assign(assigns, hosts: hosts)

    ~H"""
    <p class="mb-3 text-sm text-zinc-500 dark:text-zinc-400">
      {length(@hosts)} kanji containing <span class="font-serif">{@result["character"]}</span>
    </p>
    <p :if={@hosts == []} class="text-sm text-zinc-500">None.</p>
    <.host_grid hosts={@hosts} target={@target} />
    """
  end

  defp host_grid(assigns) do
    assigns = assign_new(assigns, :class, fn -> nil end)

    ~H"""
    <div class={["grid grid-cols-2 gap-2", @class]}>
      <button
        :for={host <- @hosts}
        type="button"
        phx-click="kanji"
        phx-target={@target}
        phx-value-char={host["character"]}
        class="flex items-center gap-3 rounded-lg px-2 py-1 text-left hover:bg-zinc-100 dark:hover:bg-zinc-800"
      >
        <span class="font-serif text-2xl">{host["character"]}</span>
        <span class="min-w-0 text-sm">
          <span class="block truncate">{host["meaning"]}</span>
          <span :if={!host["direct"]} class="text-xs text-zinc-400">nested</span>
        </span>
      </button>
    </div>
    """
  end

  # Building blocks

  defp section(assigns) do
    ~H"""
    <section class="mt-5">
      <h4 class="mb-2 text-xs font-semibold uppercase tracking-wide text-zinc-500 dark:text-zinc-400">
        {@title}
      </h4>
      {render_slot(@inner_block)}
    </section>
    """
  end

  # A list of words. Vocabulary lists pass `highlight` (the card's kanji or
  # the entry's spelling): they show each word's ruby when it fits the word,
  # with that text marked in it.
  defp word_list(assigns) do
    assigns =
      assigns
      |> assign_new(:words, fn -> [] end)
      |> assign_new(:highlight, fn -> nil end)

    ~H"""
    <ul class="divide-y divide-zinc-100 dark:divide-zinc-800">
      <li :for={word <- @words}>
        <.word_button
          id={word["id"]}
          target={@target}
          class={[
            "flex w-full items-baseline gap-2 text-left",
            if(@highlight, do: "py-2 leading-loose", else: "py-1.5")
          ]}
        >
          <span class="font-serif text-lg">
            <%= if @highlight do %>
              <.ruby
                ruby={row_ruby(word)}
                text={word["id"]["spelling"]}
                highlight={@highlight}
              />
            <% else %>
              {word["id"]["spelling"]}
            <% end %>
          </span>
          <span
            :if={!(@highlight && row_ruby(word)) and word["id"]["reading"] != word["id"]["spelling"]}
            class="text-xs text-zinc-500 dark:text-zinc-400"
          >
            {word["id"]["reading"]}
          </span>
          <span class="ml-auto truncate pl-2 text-sm text-zinc-600 dark:text-zinc-400">
            {word["gloss"]}
          </span>
        </.word_button>
      </li>
    </ul>
    """
  end

  defp word_button(assigns) do
    assigns = assign_new(assigns, :class, fn -> nil end)

    ~H"""
    <button
      type="button"
      phx-click="entry"
      phx-target={@target}
      phx-value-seq={@id["seq"]}
      phx-value-spelling={@id["spelling"]}
      phx-value-reading={@id["reading"]}
      class={["rounded hover:bg-zinc-100 dark:hover:bg-zinc-800", @class]}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  defp kanji_button(assigns) do
    assigns =
      assigns
      |> assign_new(:meaning, fn -> nil end)
      |> assign_new(:keyword, fn -> nil end)

    ~H"""
    <button
      type="button"
      phx-click="kanji"
      phx-target={@target}
      phx-value-char={@char}
      class="flex items-center gap-2 rounded-lg border border-zinc-200 dark:border-zinc-700 px-3 py-1 hover:bg-zinc-100 dark:hover:bg-zinc-800"
    >
      <span class="font-serif text-2xl">{@char}</span>
      <span :if={@meaning} class="text-sm text-zinc-600 dark:text-zinc-400">{@meaning}</span>
      <span :if={@keyword} class="text-sm text-zinc-600 dark:text-zinc-400">— {@keyword}</span>
    </button>
    """
  end

  defp reading_button(assigns) do
    assigns = assign_new(assigns, :class, fn -> nil end)

    ~H"""
    <button
      type="button"
      phx-click="kanji"
      phx-target={@target}
      phx-value-char={@char}
      phx-value-kana={@kana}
      class={[
        "flex items-baseline gap-1.5 rounded-lg border px-2.5 py-1",
        if(@active,
          do: "border-blue-500 bg-blue-50 dark:bg-blue-950",
          else: "border-zinc-200 dark:border-zinc-700 hover:bg-zinc-100 dark:hover:bg-zinc-800"
        ),
        @class
      ]}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  # Built as one string: any whitespace between the pieces (which the HEEx
  # formatter would add) shows as gaps inside the word. `highlight` marks
  # where that text occurs in the written word, inside the ruby bases, so a
  # group keeps its one reading.
  defp ruby(assigns) do
    assigns = assign_new(assigns, :highlight, fn -> nil end)
    marks = occurrences(assigns.text, assigns.highlight)

    {html, _} =
      Enum.map_reduce(ruby_segments(assigns.ruby, assigns.text), 0, fn {base, rt}, at ->
        chars = String.graphemes(base)
        base = marked(chars, at, marks)

        html =
          if rt,
            do: ["<ruby>", base, "<rt>", escape(rt), "</rt></ruby>"],
            else: base

        {html, at + length(chars)}
      end)

    assigns = assign(assigns, :html, {:safe, html})

    ~H"{@html}"
  end

  defp marked(chars, at, marks) do
    chars
    |> Enum.with_index(at)
    |> Enum.chunk_by(fn {_, i} -> MapSet.member?(marks, i) end)
    |> Enum.map(fn [{_, i} | _] = run ->
      text = escape(Enum.map_join(run, &elem(&1, 0)))

      if MapSet.member?(marks, i),
        do: [
          ~s(<mark class="rounded-sm bg-amber-200/70 text-inherit dark:bg-amber-500/30">),
          text,
          "</mark>"
        ],
        else: text
    end)
  end

  # Grapheme positions in `text` covered by occurrences of `target`.
  defp occurrences(_text, target) when target in [nil, ""], do: MapSet.new()

  defp occurrences(text, target) do
    chars = String.graphemes(text)
    want = String.graphemes(target)
    n = length(want)

    0..(length(chars) - n)//1
    |> Enum.filter(&(Enum.slice(chars, &1, n) == want))
    |> Enum.flat_map(&Enum.to_list(&1..(&1 + n - 1)))
    |> MapSet.new()
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> safe()

  defp safe({:safe, iodata}), do: iodata

  # The form the word was looked up in, when jpdbalt says it is this word's
  # but not its spelling (`display_form`): shown as the heading with its own
  # rank, without ruby. Everything else stays the canonical word's.
  defp display_form(
         %{"display_form" => %{"spelling" => spelling, "rank" => rank} = form} = result
       )
       when is_binary(spelling) and spelling != "" and (is_integer(rank) or is_nil(rank)) do
    if spelling != result["id"]["spelling"], do: form
  end

  defp display_form(_result), do: nil

  defp rank(assigns) do
    assigns = assign_new(assigns, :class, fn -> nil end)

    ~H"""
    <span
      :if={@rank}
      title="JPDB frequency rank (lower is more common)"
      class={["shrink-0 text-xs text-zinc-500 dark:text-zinc-400", @class]}
    >
      #{format_number(@rank)}
    </span>
    """
  end

  defp inflection(assigns) do
    assigns = assign_new(assigns, :query, fn -> nil end)

    ~H"""
    <p :if={@inflection} class="text-xs text-amber-700 dark:text-amber-400">
      <span :if={@query} class="font-serif">{@query} ← </span>{Enum.join(@inflection["labels"], " + ")}
    </p>
    """
  end

  defp jpdb_link(assigns) do
    assigns = assign_new(assigns, :class, fn -> nil end)

    ~H"""
    <a
      href={"https://jpdb.io/search?q=" <> URI.encode_www_form(@q)}
      target="_blank"
      rel="noopener noreferrer"
      class={["block text-xs text-zinc-500 dark:text-zinc-400 hover:underline", @class]}
    >
      Open on jpdb.io ↗
    </a>
    """
  end

  # Helpers

  @doc false
  # "小[しょう] 学[がっ] 校[こう]" -> [{"小", "しょう"}, {"学", "がっ"}, {"校", "こう"}];
  # kana runs have no reading. No ruby: the plain text.
  def ruby_segments(nil, text), do: [{text, nil}]

  def ruby_segments(ruby, _text) do
    ruby
    |> String.split(" ", trim: true)
    |> Enum.map(fn token ->
      case Regex.run(~r/^(.+)\[(.+)\]$/u, token) do
        [_, base, rt] -> {base, rt}
        nil -> {token, nil}
      end
    end)
  end

  @doc false
  # The distinct kanji in a spelling, in order.
  def kanji_in(spelling) do
    spelling
    |> String.graphemes()
    |> Enum.filter(&Regex.match?(~r/^\p{Han}$/u, &1))
    |> Enum.uniq()
  end

  # A vocabulary row's optional `ruby`, from newer jpdbalt: only if it spells
  # out exactly the row's word and reading, so a bad one can't garble it.
  defp row_ruby(%{"ruby" => ruby, "id" => %{"spelling" => spelling, "reading" => reading}})
       when is_binary(ruby) and is_binary(spelling) and is_binary(reading) do
    segments = ruby_segments(ruby, spelling)

    if Enum.map_join(segments, &elem(&1, 0)) == spelling and
         Enum.map_join(segments, fn {base, rt} -> rt || base end) == reading,
       do: ruby
  end

  defp row_ruby(_word), do: nil

  # A kanji card's optional `used_in_kanji` (the kanji containing it), from
  # newer jpdbalt; nil when absent or malformed, for the older separate view.
  defp used_in_kanji(%{"used_in_kanji" => hosts}) when is_list(hosts) do
    Enum.filter(hosts, &match?(%{"character" => c} when is_binary(c) and c != "", &1))
  end

  defp used_in_kanji(_result), do: nil

  # An entry's optional `kanji_keywords` (glyph => keyword), from newer
  # jpdbalt. Older servers omit it; anything malformed just leaves the
  # glyphs bare.
  defp kanji_keywords(%{"kanji_keywords" => %{} = keywords}), do: keywords
  defp kanji_keywords(_result), do: %{}

  # An entry's optional `composed_of` (the words it is built from), from newer
  # jpdbalt; older servers omit it. Items that couldn't be opened are dropped.
  defp composed_of(%{"composed_of" => parts}) when is_list(parts) do
    Enum.filter(parts, fn
      %{"id" => %{"seq" => seq, "spelling" => spelling, "reading" => reading}, "gloss" => gloss} ->
        is_integer(seq) and is_binary(spelling) and spelling != "" and is_binary(reading) and
          is_binary(gloss)

      _ ->
        false
    end)
  end

  defp composed_of(_result), do: []

  defp keyword(keywords, char) do
    case keywords[char] do
      keyword when is_binary(keyword) -> if String.trim(keyword) != "", do: keyword
      _ -> nil
    end
  end

  defp kanji_stats(result) do
    [
      result["strokes"] && "#{result["strokes"]} strokes",
      result["grade"] && "grade #{result["grade"]}",
      result["jlpt"] && "old JLPT N#{result["jlpt"]}",
      case result["estimated_frequency"] do
        %{"band" => band} -> band
        _ -> nil
      end
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp words_title(char, nil, _result), do: "Words with #{char}"

  defp words_title(char, kana, result),
    do: "Words where #{char} reads #{kana} (#{length(result["vocabulary"])})"

  defp format_number(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  defp query({:lookup, q}), do: q |> Lexicon.clean_query() |> then(&elem(&1, 1)) |> query_text(q)
  defp query({:kanji, char, _}), do: char
  defp query({:used_in, char}), do: char
  defp query({:entry, id, _}), do: id["spelling"]

  defp query_text(cleaned, _q) when is_binary(cleaned), do: cleaned
  defp query_text(_error, q), do: q

  defp error_message(:not_found, request), do: "No dictionary entry for “#{query(request)}”."
  defp error_message({:bad_request, message}, _request), do: message
  defp error_message(:not_configured, _request), do: "The dictionary isn't set up (JPDBALT_URL)."

  defp error_message(:unavailable, _request),
    do: "The dictionary isn't responding. Is jpdbalt-server running?"
end
