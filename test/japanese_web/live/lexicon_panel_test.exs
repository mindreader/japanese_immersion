defmodule JapaneseWeb.LexiconPanelTest do
  use JapaneseWeb.ConnCase, async: false
  use Mimic
  import Phoenix.LiveViewTest

  alias Japanese.Corpus.{Page, Story}
  alias Japanese.Lexicon
  alias JapaneseWeb.LexiconPanel

  setup :set_mimic_global
  setup :verify_on_exit!

  # Real jpdbalt responses (test/support/fixtures/lexicon).
  defp fixture(name) do
    "test/support/fixtures/lexicon/#{name}.json" |> File.read!() |> Jason.decode!()
  end

  defp open_page(conn, configured? \\ true) do
    story = %Story{name: "test_story"}
    page = %Page{number: 1, story: story.name}
    Mimic.stub(Story, :get_by_name, fn "test_story" -> {:ok, story} end)
    Mimic.stub(Story, :get_page, fn ^story, 1 -> {:ok, page} end)
    Mimic.stub(Page, :get_translation, fn ^page -> {:ok, %{translation: []}} end)
    Mimic.stub(Lexicon, :configured?, fn -> configured? end)

    {:ok, view, _html} = live(conn, ~p"/stories/test_story/1")
    view
  end

  defp lookup(view, q) do
    view |> element("#lexicon-panel") |> render_hook("lookup", %{"q" => q})
  end

  defp body(view), do: view |> element("#lexicon-panel-body") |> render()

  test "no panel without jpdbalt, so the lookup button opens jpdb.io", %{conn: conn} do
    view = open_page(conn, false)
    refute has_element?(view, "#lexicon-panel")
  end

  test "starts closed", %{conn: conn} do
    view = open_page(conn)
    assert has_element?(view, "#lexicon-panel[phx-hook=LexiconPanel].hidden")
    refute has_element?(view, "#lexicon-panel[data-lexicon-open]")
  end

  test "a lookup opens a word with ruby, senses and its kanji", %{conn: conn} do
    view = open_page(conn)
    Mimic.expect(Lexicon, :lookup, fn "来訪者", [] -> {:ok, fixture("entry")} end)

    lookup(view, "来訪者")

    assert has_element?(view, "#lexicon-panel[data-lexicon-open][data-depth=\"1\"]")
    html = body(view)
    assert html =~ ~s(<ruby>来<rt>らい</rt></ruby><ruby>訪)
    assert html =~ "visitor; caller"
    assert html =~ "#17,226"

    for char <- ~w(来 訪 者) do
      assert has_element?(
               view,
               ~s(#lexicon-panel button[phx-click=kanji][phx-value-char="#{char}"])
             )
    end
  end

  describe "the word's kanji keywords" do
    defp kanji_button(view, char),
      do: element(view, ~s(#lexicon-panel button[phx-click=kanji][phx-value-char="#{char}"]))

    test "sit beside each glyph, which still opens its card and comes back", %{conn: conn} do
      view = open_page(conn)

      Mimic.expect(Lexicon, :lookup, fn "空港", [] -> {:ok, fixture("entry_kuukou_keywords")} end)
      Mimic.expect(Lexicon, :lookup, fn "空", [mode: :kanji] -> {:ok, fixture("kanji_sora")} end)

      lookup(view, "空港")

      assert render(kanji_button(view, "空")) =~ "— empty"
      assert render(kanji_button(view, "港")) =~ "— harbor"
      html = body(view)
      assert :binary.match(html, "— empty") < :binary.match(html, "— harbor")

      kanji_button(view, "空") |> render_click()
      assert has_element?(view, "#lexicon-panel[data-depth=\"2\"]")
      assert body(view) =~ "sky"

      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      assert has_element?(view, "#lexicon-panel[data-depth=\"1\"]")
      assert render(kanji_button(view, "港")) =~ "— harbor"
    end

    test "missing, blank or malformed ones leave the glyph bare", %{conn: conn} do
      view = open_page(conn)

      entry =
        Map.put(fixture("entry"), "kanji_keywords", %{"来" => "come", "訪" => " ", "者" => 3})

      Mimic.expect(Lexicon, :lookup, fn "来訪者", [] -> {:ok, entry} end)
      lookup(view, "来訪者")

      assert render(kanji_button(view, "来")) =~ "— come"
      refute render(kanji_button(view, "訪")) =~ "—"
      refute render(kanji_button(view, "者")) =~ "—"

      malformed = Map.put(fixture("entry_kuukou"), "kanji_keywords", ["empty", "harbor"])
      Mimic.expect(Lexicon, :lookup, fn "空港", [] -> {:ok, malformed} end)
      lookup(view, "空港")
      refute body(view) =~ "—"
    end

    test "an older jpdbalt without them shows bare glyphs", %{conn: conn} do
      view = open_page(conn)
      Mimic.expect(Lexicon, :lookup, fn "空港", [] -> {:ok, fixture("entry_kuukou")} end)

      lookup(view, "空港")

      assert has_element?(view, ~s(#lexicon-panel button[phx-value-char="空"]))
      assert has_element?(view, ~s(#lexicon-panel button[phx-value-char="港"]))
      refute body(view) =~ "—"
    end
  end

  describe "what a word is composed of" do
    defp section_html(view, title),
      do: view |> element("#lexicon-panel-body section", ~r/^\s*#{title}\b/) |> render()

    test "lists its words before its kanji, each opening its entry and coming back",
         %{conn: conn} do
      view = open_page(conn)

      Mimic.expect(Lexicon, :lookup, fn "生野菜", [] ->
        {:ok, fixture("entry_namayasai_composed")}
      end)

      lookup(view, "生野菜")

      html = body(view)
      assert :binary.match(html, "Composed of") < :binary.match(html, "— life")

      parts = section_html(view, "Composed of")
      assert parts =~ "なま"
      assert parts =~ "raw; uncooked"
      assert parts =~ "やさい"
      refute parts =~ "phx-click=\"kanji\""
      assert :binary.match(parts, "raw; uncooked") < :binary.match(parts, "vegetable")

      kanji = section_html(view, "Kanji")
      assert kanji =~ "— life"
      assert kanji =~ "— plains"
      refute kanji =~ "raw; uncooked"
      refute kanji =~ "phx-click=\"entry\""

      Mimic.expect(Lexicon, :entry, fn %{"seq" => "1537370", "spelling" => "野菜"}, _ ->
        {:ok, fixture("entry_yasai")}
      end)

      view
      |> element(~s(#lexicon-panel button[phx-click=entry][phx-value-spelling="野菜"]))
      |> render_click()

      assert has_element?(view, "#lexicon-panel[data-depth=\"2\"]")
      assert body(view) =~ "marijuana"

      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      assert has_element?(view, "#lexicon-panel[data-depth=\"1\"]")
      assert section_html(view, "Composed of") =~ "raw; uncooked"
    end

    test "彼女's parts both open, including a spelling share without a percent",
         %{conn: conn} do
      view = open_page(conn)

      Mimic.stub(Lexicon, :lookup, fn "彼女", [] -> {:ok, fixture("entry_kanojo")} end)

      Mimic.stub(Lexicon, :entry, fn
        %{"seq" => "2845746", "spelling" => "彼", "reading" => "かの"}, _ ->
          {:ok, fixture("entry_kano")}

        %{"seq" => "1344940", "spelling" => "女", "reading" => "じょ"}, _ ->
          {:ok, fixture("entry_jo")}
      end)

      lookup(view, "彼女")

      for {spelling, shown} <- [{"彼", "the one and only"}, {"女", "daughter"}] do
        view
        |> element(~s(#lexicon-panel button[phx-click=entry][phx-value-spelling="#{spelling}"]))
        |> render_click()

        assert has_element?(view, "#lexicon-panel[data-depth=\"2\"]")
        assert body(view) =~ shown

        view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
        assert has_element?(view, "#lexicon-panel[data-depth=\"1\"]")
        assert section_html(view, "Composed of") =~ "woman"
      end

      # 彼の has no measured share: listed, without a percentage.
      view
      |> element(~s(#lexicon-panel button[phx-click=entry][phx-value-spelling="彼"]))
      |> render_click()

      assert section_html(view, "Spellings") =~ "彼の"
      assert section_html(view, "Spellings") =~ ~r/彼の\s*<\/button>\s*<\/span>/
    end

    test "skips malformed parts", %{conn: conn} do
      view = open_page(conn)

      entry =
        fixture("entry_namayasai_composed")
        |> Map.update!("composed_of", fn [good | _] ->
          [good, %{"id" => nil, "gloss" => "x"}, %{"gloss" => "y"}, "z"]
        end)

      Mimic.expect(Lexicon, :lookup, fn "生野菜", [] -> {:ok, entry} end)
      lookup(view, "生野菜")

      parts = section_html(view, "Composed of")
      assert parts =~ "raw; uncooked"
      assert length(String.split(parts, "phx-click=\"entry\"")) == 2
    end

    test "is omitted when absent (older jpdbalt), empty or all malformed", %{conn: conn} do
      view = open_page(conn)

      for entry <- [
            fixture("entry_namayasai"),
            Map.put(fixture("entry_namayasai"), "composed_of", []),
            Map.put(fixture("entry_namayasai"), "composed_of", %{"生" => "raw"})
          ] do
        Mimic.expect(Lexicon, :lookup, fn "生野菜", [] -> {:ok, entry} end)
        lookup(view, "生野菜")
        refute body(view) =~ "Composed of"
        assert section_html(view, "Kanji") =~ "生"
      end
    end
  end

  test "a shortlist links each word and its alternate spellings, and shows inflection",
       %{conn: conn} do
    view = open_page(conn)
    Mimic.expect(Lexicon, :lookup, fn "食べられなかった", [] -> {:ok, fixture("entry_inflected")} end)

    lookup(view, "食べられなかった")

    html = body(view)
    assert html =~ "passive/potential + negative + past"

    assert has_element?(
             view,
             ~s(#lexicon-panel button[phx-value-spelling="食べる"][phx-value-seq="1358280"])
           )
  end

  test "word -> kanji -> part -> kanji containing it -> reading filter, then back",
       %{conn: conn} do
    view = open_page(conn)

    Mimic.stub(Lexicon, :lookup, fn
      "来訪者", [] -> {:ok, fixture("entry")}
      "鳴", [mode: :kanji] -> {:ok, fixture("kanji")}
      "鳥", [mode: :used_in_kanji] -> {:ok, fixture("used")}
      "鳴", [mode: :kanji, kanji_reading: "めい"] -> {:ok, fixture("kanji_filtered")}
    end)

    lookup(view, "来訪者")

    # (The entry's own kanji are 来訪者; the chain below uses 鳴's card.)
    view
    |> element(~s(#lexicon-panel button[phx-value-char="訪"]))
    |> render_click(%{"char" => "鳴"})

    assert body(view) =~ "chirp"
    assert has_element?(view, ~s(#lexicon-panel button[phx-value-char="鳥"]), "bird")

    view
    |> element("#lexicon-panel button", "Kanji containing 鳴")
    |> render_click(%{"char" => "鳥"})

    assert body(view) =~ "kanji containing"
    assert body(view) =~ "島"

    view
    |> element(~s(#lexicon-panel .grid button[phx-value-char="鳴"]))
    |> render_click()

    view
    |> element(~s(#lexicon-panel button[phx-value-kana="めい"]))
    |> render_click()

    assert body(view) =~ "Words where 鳴 reads めい"
    assert body(view) =~ "Show all readings"
    assert has_element?(view, "#lexicon-panel[data-depth=\"5\"]")

    view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
    assert has_element?(view, "#lexicon-panel[data-depth=\"4\"]")
    assert body(view) =~ "Words with 鳴"
    refute body(view) =~ "Show all readings"

    view |> element(~s(#lexicon-panel button[aria-label=Close])) |> render_click()
    refute has_element?(view, "#lexicon-panel[data-lexicon-open]")
  end

  test "Back does nothing on the first view", %{conn: conn} do
    view = open_page(conn)
    Mimic.stub(Lexicon, :lookup, fn _, _ -> {:ok, fixture("entry")} end)
    lookup(view, "来訪者")

    assert has_element?(view, "#lexicon-panel button[aria-label=Back][disabled]")
    view |> element("#lexicon-panel") |> render_hook("back", %{})
    assert has_element?(view, "#lexicon-panel[data-lexicon-open][data-depth=\"1\"]")
  end

  test "the search box looks things up; a blank search does nothing", %{conn: conn} do
    view = open_page(conn)
    Mimic.expect(Lexicon, :lookup, fn "rain", [] -> {:ok, fixture("shortlist")} end)

    view |> element("#lexicon-panel form") |> render_submit(%{"q" => "  "})
    refute has_element?(view, "#lexicon-panel[data-lexicon-open]")

    view |> element("#lexicon-panel form") |> render_submit(%{"q" => "rain"})
    assert body(view) =~ "着く"
  end

  test "misses and outages say so and offer jpdb.io", %{conn: conn} do
    view = open_page(conn)

    Mimic.stub(Lexicon, :lookup, fn
      "ぬぬ", [] -> {:error, :not_found}
      "猫", [] -> {:error, :unavailable}
    end)

    lookup(view, "ぬぬ")
    assert body(view) =~ "No dictionary entry for “ぬぬ”"
    assert body(view) =~ "https://jpdb.io/search?q=%E3%81%AC%E3%81%AC"

    lookup(view, "猫")
    assert body(view) =~ "Is jpdbalt-server running?"
  end

  describe "vocabulary ruby and kanji containing a kanji" do
    @mark ~s(<mark class="rounded-sm bg-amber-200/70 text-inherit dark:bg-amber-500/30">)
    @rt "<rt>"

    defp row(view, spelling),
      do:
        view
        |> element(~s(#lexicon-panel button[phx-click=entry][phx-value-spelling="#{spelling}"]))
        |> render()

    defp put_ruby(card, spelling, ruby) do
      Map.update!(card, "vocabulary", fn rows ->
        Enum.map(rows, fn
          %{"id" => %{"spelling" => ^spelling}} = row -> Map.put(row, "ruby", ruby)
          row -> row
        end)
      end)
    end

    test "a kanji card's words have ruby, with the kanji marked in the written word",
         %{conn: conn} do
      view = open_page(conn)
      Mimic.expect(Lexicon, :lookup, fn "女", [mode: :kanji] -> {:ok, fixture("a35_kanji_jo")} end)

      view |> element("#lexicon-panel") |> render_hook("kanji", %{"char" => "女"})

      # 女の子: the reading is ruby, not a separate おんなのこ.
      assert row(view, "女の子") =~
               "<ruby>#{@mark}女</mark>#{@rt}おんな</rt></ruby>の<ruby>子#{@rt}こ</rt></ruby>"

      refute row(view, "女の子") =~ ~r/>\s*おんなのこ\s*</

      # Grouped: 貴女 keeps one reading over both kanji; only 女 is marked.
      assert row(view, "貴女") =~ "<ruby>貴#{@mark}女</mark>#{@rt}あなた</rt></ruby>"
      assert row(view, "貴女達") =~ "<ruby>貴#{@mark}女</mark>#{@rt}あなた</rt></ruby><ruby>達"
    end

    test "an entry's words mark the selected word across ruby groups", %{conn: conn} do
      view = open_page(conn)
      words = fixture("a35_entry_onnanoko_words")

      Mimic.expect(Lexicon, :entry, fn %{"spelling" => "女の子"}, [vocabulary: true] ->
        {:ok, words}
      end)

      view
      |> element("#lexicon-panel")
      |> render_hook("entry_words", words["id"])

      assert row(view, "女の子の日") =~
               "<ruby>#{@mark}女</mark>#{@rt}おんな</rt></ruby>#{@mark}の</mark>" <>
                 "<ruby>#{@mark}子</mark>#{@rt}こ</rt></ruby>の<ruby>日#{@rt}ひ</rt></ruby>"

      assert row(view, "女の子座り") =~ "<ruby>座#{@rt}ずわ</rt></ruby>り"
      # Not the headword, spellings or search.
      refute view |> element("#lexicon-panel-body > div") |> render() =~ "<mark"
    end

    test "missing or mismatched ruby falls back to the word and its reading", %{conn: conn} do
      view = open_page(conn)

      card =
        fixture("a35_kanji_jo")
        |> put_ruby("女性", nil)
        |> put_ruby("少女", "少[しょう] 女[おんな]")
        |> put_ruby("女子", 5)
        |> Map.update!("vocabulary", fn [first | rest] -> [Map.delete(first, "ruby") | rest] end)

      Mimic.expect(Lexicon, :lookup, fn "女", [mode: :kanji] -> {:ok, card} end)
      view |> element("#lexicon-panel") |> render_hook("kanji", %{"char" => "女"})

      for {spelling, reading} <- [{"女性", "じょせい"}, {"少女", "しょうじょ"}, {"女子", "じょし"}, {"貴女", "あなた"}] do
        html = row(view, spelling)
        refute html =~ "<ruby>"
        assert html =~ "#{@mark}女</mark>"
        assert html =~ ~r/>\s*#{reading}\s*</
      end

      assert row(view, "女の子") =~ "<ruby>"
    end

    test "Composed of shows no ruby or marks", %{conn: conn} do
      view = open_page(conn)

      Mimic.expect(Lexicon, :lookup, fn "生野菜", [] ->
        {:ok, fixture("entry_namayasai_composed")}
      end)

      lookup(view, "生野菜")

      parts = section_html(view, "Composed of")
      refute parts =~ "<mark"
      refute parts =~ "<ruby>"
    end

    test "a component with no KANJIDIC entry of its own: 饉 -> 堇 card -> host -> Back -> Back",
         %{conn: conn} do
      view = open_page(conn)

      # 饉 is a real card; 堇 is the minimal kanji card jpdbalt gives a named
      # KanjiVG component without KANJIDIC (its hosts are real).
      Mimic.expect(Lexicon, :lookup, fn "饉", [mode: :kanji] -> {:ok, fixture("a55_kanji_kin")} end)

      Mimic.expect(Lexicon, :lookup, fn "堇", [mode: :kanji] ->
        {:ok, fixture("a55_kanji_kin_component")}
      end)

      Mimic.expect(Lexicon, :lookup, fn "謹", [mode: :kanji] -> {:ok, fixture("kanji")} end)

      view |> element("#lexicon-panel") |> render_hook("kanji", %{"char" => "饉"})
      assert has_element?(view, "details#composed-of-饉 summary", "Composed of (2)")

      view
      |> element(~s(details#composed-of-饉 button[phx-click=kanji][phx-value-char="堇"]))
      |> render_click()

      assert has_element?(view, "#lexicon-panel[data-depth=\"2\"]")
      card = body(view)
      assert card =~ ~s(<div class="font-serif text-6xl">堇</div>)
      refute card =~ "No dictionary entry"
      refute has_element?(view, "details#composed-of-堇")
      refute has_element?(view, "#lexicon-panel button[phx-click=used_in]")
      assert has_element?(view, "details#used-in-kanji-堇 summary", "Used in kanji (5)")

      hosts = view |> element("details#used-in-kanji-堇") |> render()

      positions =
        for char <- ~w(謹 槿 瑾 覲 饉),
            do: elem(:binary.match(hosts, ~s(phx-value-char="#{char}")), 0)

      assert positions == Enum.sort(positions)

      view
      |> element(~s(details#used-in-kanji-堇 button[phx-value-char="謹"]))
      |> render_click()

      assert has_element?(view, "#lexicon-panel[data-depth=\"3\"]")

      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      assert has_element?(view, "details#used-in-kanji-堇 summary", "Used in kanji (5)")

      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      assert has_element?(view, "#lexicon-panel[data-depth=\"1\"]")
      assert has_element?(view, "details#composed-of-饉")
    end

    test "before jpdbalt has such cards, the 堇 link is a not-found view and Back still works",
         %{conn: conn} do
      view = open_page(conn)

      Mimic.expect(Lexicon, :lookup, fn "饉", [mode: :kanji] -> {:ok, fixture("a55_kanji_kin")} end)

      Mimic.expect(Lexicon, :lookup, fn "堇", [mode: :kanji] -> {:error, :not_found} end)

      view |> element("#lexicon-panel") |> render_hook("kanji", %{"char" => "饉"})

      view
      |> element(~s(details#composed-of-饉 button[phx-value-char="堇"]))
      |> render_click()

      assert body(view) =~ "No dictionary entry for “堇”."
      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      assert has_element?(view, "details#composed-of-饉")
    end

    test "Used in kanji: collapsed, counted, in order; part -> card -> host -> Back -> Back",
         %{conn: conn} do
      view = open_page(conn)

      Mimic.expect(Lexicon, :lookup, fn "安", [mode: :kanji] -> {:ok, fixture("a35_kanji_an")} end)
      Mimic.expect(Lexicon, :lookup, fn "女", [mode: :kanji] -> {:ok, fixture("a35_kanji_jo")} end)

      Mimic.expect(Lexicon, :lookup, fn "要", [mode: :kanji] -> {:ok, fixture("a35_kanji_you")} end)

      view |> element("#lexicon-panel") |> render_hook("kanji", %{"char" => "安"})
      assert has_element?(view, "#lexicon-panel[data-depth=\"1\"]")

      # 安's part 女
      view
      |> element(~s(#lexicon-panel button[phx-click=kanji][phx-value-char="女"]), "woman")
      |> render_click()

      assert has_element?(view, "#lexicon-panel[data-depth=\"2\"]")

      assert has_element?(
               view,
               "details#used-in-kanji-女:not([open]) summary",
               "Used in kanji (170)"
             )

      refute has_element?(view, "#lexicon-panel button[phx-click=used_in]")

      hosts = view |> element("details#used-in-kanji-女") |> render()

      assert :binary.match(hosts, ~s(phx-value-char="要")) <
               :binary.match(hosts, ~s(phx-value-char="安"))

      assert :binary.match(hosts, ~s(phx-value-char="安")) <
               :binary.match(hosts, ~s(phx-value-char="数"))

      view
      |> element(~s(details#used-in-kanji-女 button[phx-value-char="要"]))
      |> render_click()

      assert has_element?(view, "#lexicon-panel[data-depth=\"3\"]")
      assert body(view) =~ "need"

      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      assert has_element?(view, "#lexicon-panel[data-depth=\"2\"]")
      assert has_element?(view, "details#used-in-kanji-女")

      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      assert has_element?(view, "#lexicon-panel[data-depth=\"1\"]")
      assert has_element?(view, "details#used-in-kanji-安")
    end

    test "a card's parts are a folded Composed of, just before Used in kanji", %{conn: conn} do
      view = open_page(conn)

      Mimic.expect(Lexicon, :lookup, fn "鳴", [mode: :kanji] -> {:ok, fixture("kanji")} end)
      view |> element("#lexicon-panel") |> render_hook("kanji", %{"char" => "鳴"})

      assert has_element?(view, "details#composed-of-鳴:not([open]) summary", "Composed of (2)")
      assert has_element?(view, ~s(details#composed-of-鳴 button[phx-value-char="口"]), "mouth")
      assert has_element?(view, ~s(details#composed-of-鳴 button[phx-value-char="鳥"]), "bird")
      refute body(view) =~ "Parts"

      Mimic.expect(Lexicon, :lookup, fn "安", [mode: :kanji] -> {:ok, fixture("a35_kanji_an")} end)
      view |> element("#lexicon-panel") |> render_hook("kanji", %{"char" => "安"})

      html = body(view)
      assert length(String.split(html, "<details")) == 3

      assert :binary.match(html, ~s(id="composed-of-安")) <
               :binary.match(html, ~s(id="used-in-kanji-安"))
    end

    test "Used in kanji: empty is none; absent or malformed keeps the separate view",
         %{conn: conn} do
      view = open_page(conn)
      card = fixture("a35_kanji_you")

      for {payload, expect} <- [
            {Map.put(card, "used_in_kanji", []), :none},
            {Map.delete(card, "used_in_kanji"), :button},
            {Map.put(card, "used_in_kanji", %{"女" => true}), :button}
          ] do
        Mimic.expect(Lexicon, :lookup, fn "要", [mode: :kanji] -> {:ok, payload} end)
        view |> element("#lexicon-panel") |> render_hook("kanji", %{"char" => "要"})

        case expect do
          :none ->
            assert has_element?(view, "details#used-in-kanji-要 summary", "Used in kanji (0)")
            assert has_element?(view, "details#used-in-kanji-要", "None.")
            refute has_element?(view, "#lexicon-panel button[phx-click=used_in]")

          :button ->
            refute has_element?(view, "details#used-in-kanji-要")

            assert has_element?(
                     view,
                     "#lexicon-panel button[phx-click=used_in]",
                     "Kanji containing 要"
                   )
        end
      end
    end
  end

  describe "keyword editing" do
    @describetag :tmp_dir

    import Japanese.EditorFixtures

    defp kanji_card(view, char \\ "鳴", card \\ "kanji") do
      Mimic.expect(Lexicon, :lookup, fn ^char, [mode: :kanji] -> {:ok, fixture(card)} end)
      view |> element("#lexicon-panel") |> render_hook("kanji", %{"char" => char})
    end

    defp event(view, name, params),
      do: view |> element("#lexicon-panel") |> render_hook(name, params)

    defp nonce(view) do
      [_, nonce] = Regex.run(~r/name="nonce" value="([^"]+)"/, render(view))
      nonce
    end

    # Records any keyword call not expected otherwise; see refute_upstream/0.
    defp no_upstream_writes do
      test = self()
      Mimic.stub(Lexicon, :get_keyword, fn glyph -> send(test, {:upstream, glyph}) end)
      Mimic.stub(Lexicon, :put_keyword, fn glyph, _ -> send(test, {:upstream, glyph}) end)
      Mimic.stub(Lexicon, :reset_keyword, fn glyph -> send(test, {:upstream, glyph}) end)
    end

    defp refute_upstream, do: refute_received({:upstream, _})

    defp unlock(view) do
      view |> element("#keyword-edit") |> render_click()
      view |> form("#keyword-unlock-0", %{"unlock" => unlock()}) |> render_submit()
    end

    test "off: no Edit, and its events do nothing", %{conn: conn} do
      view = open_page(conn)
      kanji_card(view)
      refute has_element?(view, "#keyword-edit")
      no_upstream_writes()

      for {name, params} <- [
            {"keyword_edit", %{}},
            {"keyword_unlock", %{"unlock" => unlock(), "nonce" => "x"}},
            {"keyword_save", %{"label" => "cry", "nonce" => "x", "glyph" => "鳴"}},
            {"keyword_reset", %{"nonce" => "x"}}
          ] do
        event(view, name, params)
      end

      refute has_element?(view, "form[phx-submit^=keyword]")
      refute_upstream()
    end

    test "Edit is beside a kanji card's own keyword, set or not, and nowhere else",
         %{conn: conn, tmp_dir: dir} do
      enable_editor!(dir)
      view = open_page(conn)

      Mimic.expect(Lexicon, :lookup, fn "来訪者", [] -> {:ok, fixture("entry")} end)
      lookup(view, "来訪者")
      refute has_element?(view, "#keyword-edit")

      kanji_card(view)
      assert has_element?(view, "#keyword-edit", "Edit")

      Mimic.expect(Lexicon, :lookup, fn "覀", [mode: :kanji] ->
        {:ok, Map.put(fixture("kanji"), "keyword", nil) |> Map.put("character", "覀")}
      end)

      event(view, "kanji", %{"char" => "覀"})
      assert has_element?(view, "#keyword-edit")
    end

    test "unlock, edit, save: the card's own glyph, then the card again",
         %{conn: conn, tmp_dir: dir} do
      enable_editor!(dir)
      view = open_page(conn)
      Mimic.expect(Lexicon, :lookup, fn "来訪者", [] -> {:ok, fixture("entry")} end)
      lookup(view, "来訪者")
      kanji_card(view)

      view |> element("#keyword-edit") |> render_click()
      assert has_element?(view, "#keyword-unlock-0 input[type=password][name=unlock]")
      refute has_element?(view, "#keyword-unlock-0[phx-change]")

      # A wrong secret: a generic failure, a fresh form, nothing sent.
      no_upstream_writes()
      html = view |> form("#keyword-unlock-0", %{"unlock" => token()}) |> render_submit()
      assert html =~ "Couldn&#39;t unlock."
      assert has_element?(view, "#keyword-unlock-1")
      refute html =~ token()
      refute_upstream()

      Mimic.expect(Lexicon, :get_keyword, fn "鳴" -> {:ok, "chirp"} end)
      view |> form("#keyword-unlock-1", %{"unlock" => unlock()}) |> render_submit()
      assert has_element?(view, ~s(input[name=label][value=chirp]))
      assert has_element?(view, "button[phx-click=keyword_reset]")

      Mimic.expect(Lexicon, :put_keyword, fn "鳴", "cry out" -> {:ok, "cry out"} end)

      Mimic.expect(Lexicon, :lookup, fn "鳴", [mode: :kanji] ->
        {:ok, Map.put(fixture("kanji"), "keyword", "cry out")}
      end)

      # A glyph in the event is ignored: it is the card's.
      view
      |> element("form[phx-submit=keyword_save]")
      |> render_submit(%{"label" => "  cry out ", "glyph" => "口"})

      refute has_element?(view, "form[phx-submit^=keyword]")
      assert has_element?(view, "#lexicon-panel[data-depth=\"2\"]")
      assert body(view) =~ "cry out"
      refute render(view) =~ token()

      # The word below is shown again from jpdbalt on the way Back.
      Mimic.expect(Lexicon, :lookup, fn "来訪者", [] -> {:ok, fixture("entry")} end)
      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      assert has_element?(view, "#lexicon-panel[data-depth=\"1\"]")

      # Still unlocked: Edit goes straight to the label.
      kanji_card(view)
      Mimic.expect(Lexicon, :get_keyword, fn "鳴" -> {:ok, "cry out"} end)
      view |> element("#keyword-edit") |> render_click()
      assert has_element?(view, ~s(input[name=label][value="cry out"]))
    end

    test "a passphrase is typed exactly as written in its file", %{conn: conn, tmp_dir: dir} do
      phrase = " 鳴く鳥, «quiet» — please! "
      enable_editor!(dir, unlock_file: secret_file!(dir, "phrase", phrase <> "\n"))
      view = open_page(conn)
      kanji_card(view)
      view |> element("#keyword-edit") |> render_click()

      assert has_element?(
               view,
               ~s(#keyword-unlock-0 input[type=password][placeholder=Passphrase])
             )

      no_upstream_writes()

      for {typed, attempt} <- Enum.with_index([String.trim(phrase), phrase <> "\r\n", ""]) do
        html =
          view |> form("#keyword-unlock-#{attempt}", %{"unlock" => typed}) |> render_submit()

        assert html =~ "Couldn&#39;t unlock."
        refute html =~ "«quiet»"
      end

      refute_upstream()
      Mimic.expect(Lexicon, :get_keyword, fn "鳴" -> {:ok, nil} end)
      view |> form("#keyword-unlock-3", %{"unlock" => phrase}) |> render_submit()
      assert has_element?(view, "form[phx-submit=keyword_save]")
      refute render(view) =~ "«quiet»"
    end

    test "reset and cancel", %{conn: conn, tmp_dir: dir} do
      enable_editor!(dir)
      view = open_page(conn)
      kanji_card(view)
      Mimic.expect(Lexicon, :get_keyword, fn "鳴" -> {:ok, "cry out"} end)
      unlock(view)

      view |> element("button", "Cancel") |> render_click()
      refute has_element?(view, "form[phx-submit^=keyword]")

      Mimic.expect(Lexicon, :get_keyword, fn "鳴" -> {:ok, "cry out"} end)
      view |> element("#keyword-edit") |> render_click()
      Mimic.expect(Lexicon, :reset_keyword, fn "鳴" -> {:ok, nil} end)
      Mimic.expect(Lexicon, :lookup, fn "鳴", [mode: :kanji] -> {:ok, fixture("kanji")} end)
      view |> element("button[phx-click=keyword_reset]") |> render_click()
      refute has_element?(view, "form[phx-submit^=keyword]")
      assert body(view) =~ "chirp"
    end

    test "a failed save is generic and keeps the card and the draft form",
         %{conn: conn, tmp_dir: dir} do
      enable_editor!(dir)
      view = open_page(conn)
      kanji_card(view)
      Mimic.expect(Lexicon, :get_keyword, fn "鳴" -> {:ok, nil} end)
      unlock(view)
      refute has_element?(view, "button[phx-click=keyword_reset]")

      Mimic.expect(Lexicon, :put_keyword, fn "鳴", "cry" -> {:error, :unavailable} end)

      html =
        view |> element("form[phx-submit=keyword_save]") |> render_submit(%{"label" => "cry"})

      assert html =~ "Couldn&#39;t save the keyword."
      assert has_element?(view, "#lexicon-panel[data-depth=\"1\"]")
      assert has_element?(view, "form[phx-submit=keyword_save] input[name=label][value=cry]")

      # Nothing that isn't a label reaches jpdbalt.
      no_upstream_writes()

      for label <- ["  ", String.duplicate("あ", 171), "a\nb"] do
        view |> element("form[phx-submit=keyword_save]") |> render_submit(%{"label" => label})
      end

      refute_upstream()
    end

    test "forged, stale and expired edits never reach jpdbalt", %{conn: conn, tmp_dir: dir} do
      enable_editor!(dir, grant_ms: 50)
      view = open_page(conn)
      kanji_card(view)

      # Not unlocked: no save or reset, whatever is sent.
      view |> element("#keyword-edit") |> render_click()
      locked_nonce = nonce(view)
      no_upstream_writes()
      event(view, "keyword_save", %{"label" => "cry", "nonce" => locked_nonce})
      event(view, "keyword_reset", %{"nonce" => locked_nonce})
      event(view, "keyword_unlock", %{"unlock" => unlock(), "nonce" => "forged"})
      event(view, "keyword_unlock", %{"unlock" => [unlock()], "nonce" => locked_nonce})
      # (the malformed one only counts as a failed try)
      assert has_element?(view, "#keyword-unlock-1")
      refute_upstream()

      # Unlocked, but another card is shown now: the old edit is gone.
      Mimic.expect(Lexicon, :get_keyword, fn "鳴" -> {:ok, nil} end)
      view |> form("#keyword-unlock-1", %{"unlock" => unlock()}) |> render_submit()
      old_nonce = nonce(view)
      kanji_card(view, "安", "a35_kanji_an")
      refute has_element?(view, "form[phx-submit^=keyword]")
      event(view, "keyword_save", %{"label" => "cry", "nonce" => old_nonce})
      event(view, "keyword_reset", %{"nonce" => old_nonce})
      refute_upstream()

      # Back on 鳴 with a new edit, the old nonce still doesn't work.
      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      Mimic.expect(Lexicon, :get_keyword, fn "鳴" -> {:ok, nil} end)
      view |> element("#keyword-edit") |> render_click()
      event(view, "keyword_save", %{"label" => "cry", "nonce" => old_nonce})
      event(view, "keyword_save", %{"label" => "cry"})
      refute_upstream()

      # Expired: back to unlocking.
      Process.sleep(60)
      html = event(view, "keyword_save", %{"label" => "cry", "nonce" => nonce(view)})
      assert html =~ "Unlock again."
      assert has_element?(view, "form[phx-submit=keyword_unlock]")
      refute_upstream()
    end

    test "a new LiveView must unlock again", %{conn: conn, tmp_dir: dir} do
      enable_editor!(dir)
      view = open_page(conn)
      kanji_card(view)
      Mimic.stub(Lexicon, :get_keyword, fn "鳴" -> {:ok, nil} end)
      unlock(view)
      assert has_element?(view, "form[phx-submit=keyword_save]")

      view = open_page(conn)
      kanji_card(view)
      view |> element("#keyword-edit") |> render_click()
      assert has_element?(view, "form[phx-submit=keyword_unlock]")
    end
  end

  describe "a word looked up in another form (display_form)" do
    @canonical %{"seq" => 1_602_550, "spelling" => "膨れる", "reading" => "ふくれる"}

    defp lookup_fukureru(view, change \\ & &1) do
      Mimic.expect(Lexicon, :lookup, fn "ふくれる", [] ->
        {:ok, change.(fixture("a57_lookup_fukureru"))}
      end)

      lookup(view, "ふくれる")
    end

    defp heading(view), do: view |> element("#lexicon-panel-body > div:first-child") |> render()

    test "the heading is the form looked up, with its own rank and no ruby", %{conn: conn} do
      view = open_page(conn)
      lookup_fukureru(view)

      heading = heading(view)
      assert heading =~ "ふくれる"
      assert heading =~ "#19,585"
      refute heading =~ "<ruby>"
      refute body(view) =~ "#8,942"

      # Everything else is the canonical word's.
      assert has_element?(view, ~s(#lexicon-panel button[phx-click=kanji][phx-value-char="膨"]))
      assert body(view) =~ ~r/Spellings.*膨れる/s

      assert has_element?(
               view,
               ~s(button[phx-click=entry_words][phx-value-seq="1602550"][phx-value-spelling="膨れる"][phx-value-reading="ふくれる"]),
               "Words containing 膨れる"
             )
    end

    test "kept when the same word's vocabulary is fetched, which comes without it",
         %{conn: conn} do
      view = open_page(conn)
      lookup_fukureru(view)

      Mimic.expect(Lexicon, :entry, fn id, [vocabulary: true] ->
        assert id == %{"seq" => "1602550", "spelling" => "膨れる", "reading" => "ふくれる"}
        words = fixture("a57_entry_fukureru_words")
        refute Map.has_key?(words, "display_form")
        {:ok, words}
      end)

      view |> element("button[phx-click=entry_words]") |> render_click()

      assert has_element?(view, "#lexicon-panel[data-depth=\"2\"]")
      assert body(view) =~ "Words containing 膨れる"
      assert heading(view) =~ "ふくれる"
      assert heading(view) =~ "#19,585"
      refute heading(view) =~ "<ruby>"

      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()
      assert has_element?(view, "#lexicon-panel[data-depth=\"1\"]")
      assert heading(view) =~ "#19,585"
    end

    test "not carried to another word, or by a plain entry", %{conn: conn} do
      view = open_page(conn)
      lookup_fukureru(view)
      other = %{"seq" => "1602550", "spelling" => "脹れる", "reading" => "ふくれる"}

      Mimic.expect(Lexicon, :entry, fn ^other, [vocabulary: true] ->
        {:ok, %{fixture("a57_entry_fukureru_words") | "id" => Map.put(other, "seq", 1_602_550)}}
      end)

      view |> element("#lexicon-panel") |> render_hook("entry_words", other)
      refute heading(view) =~ "#19,585"
      assert heading(view) =~ "<ruby>"

      view |> element(~s(#lexicon-panel button[aria-label=Back])) |> render_click()

      Mimic.expect(Lexicon, :entry, fn _id, [vocabulary: false] ->
        {:ok, fixture("a57_entry_fukureru_words") |> Map.delete("vocabulary")}
      end)

      view |> element("#lexicon-panel") |> render_hook("entry", @canonical)
      assert heading(view) =~ "<ruby>"
      assert heading(view) =~ "#8,942"
    end

    test "absent, malformed or the canonical spelling: the canonical heading", %{conn: conn} do
      view = open_page(conn)

      for change <- [
            &Map.delete(&1, "display_form"),
            &Map.put(&1, "display_form", %{"spelling" => "膨れる", "rank" => 1}),
            &Map.put(&1, "display_form", %{"spelling" => "ふくれる", "rank" => "19585"}),
            &Map.put(&1, "display_form", %{"spelling" => ""}),
            &Map.put(&1, "display_form", "ふくれる")
          ] do
        lookup_fukureru(view, change)
        assert heading(view) =~ "<ruby>膨<rt>ふく</rt></ruby>れる"
        assert heading(view) =~ "#8,942"
      end

      lookup_fukureru(view, &put_in(&1, ["display_form", "rank"], nil))
      assert heading(view) =~ "ふくれる"
      refute heading(view) =~ "#"
    end
  end

  test "ruby_segments/2 and kanji_in/1" do
    assert LexiconPanel.ruby_segments("小[しょう] 学[がっ] 校[こう]", "小学校") ==
             [{"小", "しょう"}, {"学", "がっ"}, {"校", "こう"}]

    assert LexiconPanel.ruby_segments("止[と] まる", "止まる") == [{"止", "と"}, {"まる", nil}]
    assert LexiconPanel.ruby_segments(nil, "いらっしゃいませ") == [{"いらっしゃいませ", nil}]
    assert LexiconPanel.kanji_in("お茶を飲み茶") == ["茶", "飲"]
  end
end
