defmodule Japanese.EditorFixtures do
  @moduledoc false
  # Turns keyword editing on with synthetic secrets in a test's tmp_dir, and
  # back off when the test exits.

  alias Japanese.Lexicon.Editor

  @token "test-keyword-token-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
  @unlock "test-editor-unlock-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"
  @origin "http://127.0.0.1:4002"

  def token, do: @token
  def unlock, do: @unlock
  def origin, do: @origin

  def secret_file!(dir, name, contents, mode \\ 0o600) do
    path = Path.join(dir, name)
    File.write!(path, contents)
    File.chmod!(path, mode)
    path
  end

  def editor_config(dir, overrides \\ []) do
    Keyword.merge(
      [
        token_file: secret_file!(dir, "keyword-token", @token <> "\n"),
        unlock_file: secret_file!(dir, "editor-unlock", @unlock),
        origin: @origin
      ],
      overrides
    )
  end

  def enable_editor!(dir, overrides \\ []) do
    lexicon = Application.get_env(:japanese, Japanese.Lexicon)
    Application.put_env(:japanese, Japanese.Lexicon, url: "http://127.0.0.1:7457")
    Application.put_env(:japanese, Editor, editor_config(dir, overrides))
    :enabled = Editor.setup()

    ExUnit.Callbacks.on_exit(fn ->
      Application.delete_env(:japanese, Editor)

      if lexicon,
        do: Application.put_env(:japanese, Japanese.Lexicon, lexicon),
        else: Application.delete_env(:japanese, Japanese.Lexicon)

      Editor.setup()
    end)
  end
end
