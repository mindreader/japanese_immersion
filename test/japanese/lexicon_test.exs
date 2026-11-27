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
end
