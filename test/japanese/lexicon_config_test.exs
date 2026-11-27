defmodule Test.Japanese.LexiconConfig do
  # Reads config/runtime.exs as dev would; JPDBALT_URL is process-global.
  use ExUnit.Case, async: false

  @default "https://jpdbalt.internal.mcwebsite.net"

  setup do
    saved = System.get_env("JPDBALT_URL")

    on_exit(fn ->
      if saved, do: System.put_env("JPDBALT_URL", saved), else: System.delete_env("JPDBALT_URL")
    end)
  end

  defp runtime_url(env \\ :dev) do
    Config.Reader.read!("config/runtime.exs", env: env)
    |> get_in([:japanese, Japanese.Lexicon, :url])
  end

  test "unset JPDBALT_URL defaults to the shared jpdbalt" do
    System.delete_env("JPDBALT_URL")
    assert runtime_url() == @default
  end

  test "an explicit JPDBALT_URL wins" do
    System.put_env("JPDBALT_URL", "http://127.0.0.1:7457")
    assert runtime_url() == "http://127.0.0.1:7457"
  end

  test "an empty JPDBALT_URL turns the dictionary off" do
    System.put_env("JPDBALT_URL", "")
    assert runtime_url() == ""
  end

  test "tests get no default" do
    System.delete_env("JPDBALT_URL")
    assert runtime_url(:test) == nil
  end
end
