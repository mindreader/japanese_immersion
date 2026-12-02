defmodule Japanese.Lexicon.EditorTest do
  use ExUnit.Case, async: false

  import Japanese.EditorFixtures
  alias Japanese.Lexicon.Editor

  @moduletag :tmp_dir
  @upstream "http://127.0.0.1:7457"

  test "off unless configured", %{tmp_dir: dir} do
    assert Editor.load([], @upstream) == :disabled
    assert Editor.load([token_file: "", unlock_file: nil, origin: ""], @upstream) == :disabled
    assert {:ok, state} = Editor.load(editor_config(dir), @upstream)
    assert state.token == token()
    assert state.origin == origin()
    refute inspect(state) =~ unlock()
  end

  test "any part missing or invalid leaves it off, without naming a secret", %{tmp_dir: dir} do
    base = editor_config(dir)
    short = secret_file!(dir, "short", String.duplicate("a", 31))
    spaced = secret_file!(dir, "spaced", String.duplicate("a", 40) <> " ")
    shared = secret_file!(dir, "shared", unlock(), 0o644)
    same = secret_file!(dir, "same", unlock())

    for {overrides, upstream} <- [
          {[token_file: nil], @upstream},
          {[unlock_file: ""], @upstream},
          {[origin: nil], @upstream},
          {[token_file: Path.join(dir, "missing")], @upstream},
          {[token_file: dir], @upstream},
          {[token_file: short], @upstream},
          {[unlock_file: spaced], @upstream},
          {[unlock_file: shared], @upstream},
          {[token_file: same], @upstream},
          {[origin: "http://reader.example"], @upstream},
          {[origin: "https://reader.example/"], @upstream},
          {[origin: "https://reader.example:443"], @upstream},
          {[origin: "https://Reader.example"], @upstream},
          {[origin: "https://u@reader.example"], @upstream},
          {[origin: "http://localhost:4000"], @upstream},
          {[], "http://jpdbalt.example"},
          {[], "http://localhost:7457"},
          {[], "https://u:p@jpdbalt.example"},
          {[], ""}
        ] do
      assert {:error, problem} = Editor.load(Keyword.merge(base, overrides), upstream),
             "#{inspect(overrides)} #{upstream}"

      refute problem =~ token()
      refute problem =~ unlock()
    end
  end

  test "accepted origins and upstreams", %{tmp_dir: dir} do
    for {origin, upstream} <- [
          {"https://reader.example", "https://jpdbalt.example"},
          {"https://reader.example:8443", "http://127.0.0.1:7457"},
          {"http://127.0.0.1:4000", "http://[::1]:7457/"},
          {"http://[::1]:4000", "https://jpdbalt.internal.mcwebsite.net"}
        ] do
      assert {:ok, _} = Editor.load(editor_config(dir, origin: origin), upstream)
    end
  end

  test "an unlock is the exact secret, and lasts at most 15 minutes", %{tmp_dir: dir} do
    refute Editor.unlock?(unlock())
    enable_editor!(dir, grant_ms: :timer.hours(1))

    assert Editor.enabled?()
    assert Editor.unlock?(unlock())
    refute Editor.unlock?(unlock() <> "x")
    refute Editor.unlock?(token())
    refute Editor.unlock?(nil)
    assert Editor.grant_ms() == :timer.minutes(15)
  end

  test "the unlock secret is filtered from logged event parameters" do
    assert Phoenix.Logger.filter_values(%{"unlock" => "s", "nonce" => "n"}) ==
             %{"unlock" => "[FILTERED]", "nonce" => "n"}
  end
end
