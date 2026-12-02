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

  describe "systemd credentials" do
    @dir "/run/credentials/japanese-immersion.service"
    @cred @dir <> "/editor-unlock"

    defp stat(type, uid, gid, mode),
      do: {:ok, %File.Stat{type: type, uid: uid, gid: gid, mode: mode}}

    # What systemd sets up, as File.lstat/1 would see it.
    @layout %{
      "/run" => {:directory, 0, 0, 0o40755},
      "/run/credentials" => {:directory, 0, 0, 0o40755},
      @dir => {:directory, 0, 0, 0o40500},
      @cred => {:regular, 0, 0, 0o100440}
    }

    defp lstat(layout) do
      fn path ->
        case layout[path] do
          {type, uid, gid, mode} -> stat(type, uid, gid, mode)
          nil -> {:error, :enoent}
        end
      end
    end

    defp credential?(changes \\ %{}, path \\ @cred, dir \\ @dir),
      do: Editor.credential?(path, dir, lstat(Map.merge(@layout, changes)))

    test "root:root 0440 in the service's root-only directory" do
      assert credential?()
      assert credential?(%{@dir => {:directory, 0, 0, 0o40550}})
      assert credential?(%{"/run" => {:directory, 0, 5, 0o41755}})
    end

    test "only the exact path, named by CREDENTIALS_DIRECTORY byte for byte" do
      refute credential?(%{}, @cred, nil)
      refute credential?(%{}, @cred, @dir <> "/")
      refute credential?(%{}, @cred, "/run/credentials/other.service")
      refute credential?(%{}, "/run/credentials/other.service/editor-unlock", @dir)
      refute credential?(%{}, @dir <> "/sub/editor-unlock", @dir)
      refute credential?(%{}, @dir <> "//editor-unlock", @dir)
      refute credential?(%{}, @dir <> "/../japanese-immersion.service/editor-unlock", @dir)
      refute credential?(%{}, @dir <> "/", @dir)
      refute credential?(%{}, @dir <> "/..", @dir)
      refute credential?(%{}, "/run/./credentials/japanese-immersion.service/editor-unlock", @dir)
    end

    test "anything else about the layout is refused" do
      for changes <- [
            # the file
            %{@cred => {:regular, 0, 0, 0o100400}},
            %{@cred => {:regular, 0, 0, 0o100444}},
            %{@cred => {:regular, 0, 0, 0o100640}},
            %{@cred => {:regular, 0, 0, 0o102440}},
            %{@cred => {:regular, 0, 0, 0o101440}},
            %{@cred => {:regular, 1000, 0, 0o100440}},
            %{@cred => {:regular, 0, 1000, 0o100440}},
            %{@cred => {:symlink, 0, 0, 0o120777}},
            %{@cred => {:directory, 0, 0, 0o40440}},
            %{@cred => nil},
            # the service directory
            %{@dir => {:directory, 0, 0, 0o40700}},
            %{@dir => {:directory, 0, 0, 0o40555}},
            %{@dir => {:directory, 0, 1000, 0o40500}},
            %{@dir => {:directory, 1000, 0, 0o40500}},
            %{@dir => {:symlink, 0, 0, 0o120777}},
            # the directories above it
            %{"/run" => {:directory, 0, 0, 0o40775}},
            %{"/run" => {:directory, 1000, 0, 0o40755}},
            %{"/run" => {:symlink, 0, 0, 0o120777}},
            %{"/run/credentials" => {:directory, 0, 0, 0o40757}},
            %{"/run/credentials" => {:symlink, 0, 0, 0o120777}},
            %{"/run/credentials" => nil}
          ] do
        refute credential?(changes), inspect(changes)
      end
    end

    test "ordinary files keep the private-file rule, CREDENTIALS_DIRECTORY or not",
         %{tmp_dir: dir} do
      base = editor_config(dir)
      group = secret_file!(dir, "group", unlock(), 0o440)
      world = secret_file!(dir, "world", unlock(), 0o644)
      owner_only = secret_file!(dir, "owner-only", unlock(), 0o400)
      link = Path.join(dir, "link")
      File.ln_s!(group, link)

      for credentials_directory <- [nil, dir] do
        if credentials_directory,
          do: System.put_env("CREDENTIALS_DIRECTORY", credentials_directory),
          else: System.delete_env("CREDENTIALS_DIRECTORY")

        assert {:ok, _} = Editor.load(Keyword.put(base, :unlock_file, owner_only), @upstream)

        for path <- [group, world, link] do
          assert {:error, problem} = Editor.load(Keyword.put(base, :unlock_file, path), @upstream)
          assert problem =~ "readable by others"
        end
      end
    after
      System.delete_env("CREDENTIALS_DIRECTORY")
    end
  end
end
