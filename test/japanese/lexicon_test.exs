defmodule Test.Japanese.Lexicon do
  use ExUnit.Case, async: false
  use Mimic

  alias Japanese.Lexicon

  setup :verify_on_exit!

  setup do
    Application.put_env(:japanese, Lexicon, url: "http://127.0.0.1:7457/")
    on_exit(fn -> Application.delete_env(:japanese, Lexicon) end)
  end

  describe "clean_query/1" do
    test "strips brackets, quotes, punctuation and spaces from both ends only" do
      assert Lexicon.clean_query("「止まった」") == {:ok, "止まった"}
      assert Lexicon.clean_query("　『救国の乙女』様」。") == {:ok, "救国の乙女』様"}
      assert Lexicon.clean_query("（猫）！？") == {:ok, "猫"}
      assert Lexicon.clean_query("コーヒー") == {:ok, "コーヒー"}
      assert Lexicon.clean_query("to wait") == {:ok, "to wait"}
    end

    test "rejects nothing and sentences" do
      assert {:error, {:bad_request, _}} = Lexicon.clean_query("……")
      assert {:error, {:bad_request, _}} = Lexicon.clean_query(String.duplicate("あ", 41))
    end
  end

  describe "lookup/2" do
    test "sends the cleaned query and options, and returns the decoded result" do
      Mimic.expect(Req, :get, fn url, opts ->
        assert url == "http://127.0.0.1:7457/v1/lookup"
        assert opts[:params] == [q: "時", mode: "kanji", kanji_reading: "toki"]
        assert {"connection", "close"} in opts[:headers]
        assert opts[:retry] == false
        {:ok, %Req.Response{status: 200, body: %{"kind" => "kanji"}}}
      end)

      assert {:ok, %{"kind" => "kanji"}} =
               Lexicon.lookup("「時」", mode: :kanji, kanji_reading: "toki")
    end

    test "auto mode sends no mode; used_in_kanji is spelled as jpdbalt wants" do
      Mimic.expect(Req, :get, 2, fn _url, opts ->
        send(self(), {:params, opts[:params]})
        {:ok, %Req.Response{status: 200, body: %{"kind" => "shortlist"}}}
      end)

      Lexicon.lookup("つく")
      Lexicon.lookup("鳥", mode: :used_in_kanji)

      assert_received {:params, [q: "つく"]}
      assert_received {:params, [q: "鳥", mode: "used-in-kanji"]}
    end

    test "maps jpdbalt's errors" do
      Mimic.expect(Req, :get, 4, fn _url, opts ->
        case opts[:params][:q] do
          "a" -> {:ok, %Req.Response{status: 404, body: %{"error" => "not_found"}}}
          "b" -> {:ok, %Req.Response{status: 400, body: %{"message" => "bad pick"}}}
          "c" -> {:ok, %Req.Response{status: 500, body: %{"error" => "internal"}}}
          "d" -> {:error, %Req.TransportError{reason: :econnrefused}}
        end
      end)

      assert Lexicon.lookup("a") == {:error, :not_found}
      assert Lexicon.lookup("b") == {:error, {:bad_request, "bad pick"}}

      ExUnit.CaptureLog.capture_log(fn ->
        assert Lexicon.lookup("c") == {:error, :unavailable}
        assert Lexicon.lookup("d") == {:error, :unavailable}
      end)
    end

    test "a query that cleans to nothing never reaches jpdbalt" do
      Mimic.reject(&Req.get/2)
      assert {:error, {:bad_request, _}} = Lexicon.lookup("「」")
    end

    test "without JPDBALT_URL nothing is sent" do
      Application.delete_env(:japanese, Lexicon)
      Mimic.reject(&Req.get/2)
      refute Lexicon.configured?()
      assert Lexicon.lookup("猫") == {:error, :not_configured}
    end
  end

  test "entry/2 sends the id verbatim" do
    Mimic.expect(Req, :get, fn "http://127.0.0.1:7457/v1/entry", opts ->
      assert opts[:params] == [seq: 1, spelling: "止まる", reading: "とまる", vocabulary: "true"]
      {:ok, %Req.Response{status: 200, body: %{"kind" => "entry"}}}
    end)

    id = %{"seq" => 1, "spelling" => "止まる", "reading" => "とまる"}
    assert {:ok, %{"kind" => "entry"}} = Lexicon.entry(id, vocabulary: true)
  end

  describe "keywords" do
    @describetag :tmp_dir

    import Japanese.EditorFixtures

    test "off: nothing is sent" do
      Mimic.reject(&Req.request/1)
      assert Lexicon.get_keyword("時") == {:error, :unavailable}
      assert Lexicon.put_keyword("時", "o'clock") == {:error, :unavailable}
      assert Lexicon.reset_keyword("時") == {:error, :unavailable}
    end

    test "on: the bearer to the configured URL only, the label as text", %{tmp_dir: dir} do
      enable_editor!(dir)

      Mimic.expect(Req, :request, 3, fn opts ->
        assert opts[:url] == "http://127.0.0.1:7457/v1/keywords"
        assert opts[:params] == [glyph: "時"]
        assert {"authorization", "Bearer " <> token()} in opts[:headers]
        assert opts[:redirect] == false
        assert opts[:retry] == false
        send(self(), {:sent, opts[:method], opts[:body], opts[:headers]})
        label = if opts[:method] == :put, do: opts[:body]
        {:ok, %Req.Response{status: 200, body: %{"glyph" => "時", "label" => label}}}
      end)

      assert Lexicon.get_keyword("時") == {:ok, nil}
      assert Lexicon.put_keyword("時", "o'clock") == {:ok, "o'clock"}
      assert Lexicon.reset_keyword("時") == {:ok, nil}

      assert_received {:sent, :get, nil, _}
      assert_received {:sent, :put, "o'clock", headers}
      assert {"content-type", "text/plain; charset=utf-8"} in headers
      assert_received {:sent, :delete, nil, _}
    end

    test "every failure is the same, and nothing secret is logged", %{tmp_dir: dir} do
      enable_editor!(dir)

      responses = [
        {:ok, %Req.Response{status: 401, body: %{"error" => "unauthorized"}}},
        {:ok, %Req.Response{status: 302, headers: %{"location" => ["https://evil.example"]}}},
        {:ok, %Req.Response{status: 200, body: %{"glyph" => "日", "label" => "sun"}}},
        {:ok, %Req.Response{status: 200, body: "not json"}},
        {:error, %Req.TransportError{reason: :econnrefused}}
      ]

      Mimic.expect(Req, :request, length(responses), fn _opts ->
        [response | rest] = Process.get(:responses, responses)
        Process.put(:responses, rest)
        response
      end)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          for _ <- responses,
              do: assert(Lexicon.put_keyword("時", "secret-label") == {:error, :unavailable})
        end)

      refute log =~ token()
      refute log =~ "secret-label"
    end

    test "only a single glyph", %{tmp_dir: dir} do
      enable_editor!(dir)
      Mimic.reject(&Req.request/1)
      assert Lexicon.get_keyword("時間") == {:error, :unavailable}
      assert Lexicon.get_keyword("") == {:error, :unavailable}
    end
  end
end
