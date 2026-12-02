defmodule Japanese.Lexicon.Editor do
  @moduledoc """
  Opt-in editing of jpdbalt's personal kanji keywords from the dictionary
  panel (`JapaneseWeb.LexiconPanel`).

  The reader has no user accounts, so editing is guarded by its own unlock
  passphrase, typed in the panel, and only offered when all of these are
  set:

    * `JPDBALT_KEYWORD_TOKEN_FILE` - the bearer token of jpdbalt's keyword
      API (`jpdbalt-server --keyword-token-file`). Sent only from this
      server to jpdbalt, never to a browser.
    * `JPDBALT_EDITOR_UNLOCK_FILE` - the unlock passphrase, different from
      the token. Never sent to jpdbalt.
    * `JPDBALT_EDITOR_ORIGIN` - the reader's own origin as browsers send it,
      e.g. `https://japanese.example.net` or, for development,
      `http://127.0.0.1:4000`: scheme and host (and port, unless the
      default), nothing else.

  `JPDBALT_URL` must be HTTPS, or HTTP to a literal loopback address.

  The token file holds one token of at least 32 base64url characters
  (`A-Z a-z 0-9 - _`), optionally ending in a newline (LF). The passphrase
  file holds one line of UTF-8 text: anything but control characters and
  line breaks, not only spaces, at most 256 bytes, optionally ending in one
  LF or CRLF. It is used exactly as written, spaces and punctuation
  included, and typed the same way to unlock. Use a long phrase used
  nowhere else. Both files must not be readable by group or others (mode 0600 or 0400, owned by the service
  user). The one exception is a systemd credential of the
  `japanese-immersion` service (`LoadCredential=`), passed as
  `$CREDENTIALS_DIRECTORY/NAME`: exactly
  `/run/credentials/japanese-immersion.service/NAME`, with
  `CREDENTIALS_DIRECTORY` set to that directory by systemd, the directory
  root:root 0500 or 0550 under root-owned `/run` and `/run/credentials`, and
  the file a plain root:root 0440 file (no symlinks anywhere). The reader
  doesn't get around the OS: if systemd doesn't let the service read it, it
  still can't. For example, with an editor (so the phrase is never on a
  command line):

      umask 077
      head -c 32 /dev/urandom | basenc --base64url | tr -d = > keyword-token
      $EDITOR editor-unlock

  and give jpdbalt-server the same keyword token file. Any of the three
  variables set but the whole not valid leaves editing off, with a warning
  at startup naming the problem (never the secrets).

  While editing is on, the LiveView socket (`/live/websocket` and every
  `/live/longpoll` request) also requires exactly one `Origin` header equal
  to `JPDBALT_EDITOR_ORIGIN` (see `JapaneseWeb.Endpoint`), so the reader
  must be opened at that origin. Otherwise sockets accept any origin, as
  before.

  An unlock lasts 15 minutes, and only in that LiveView process: a reload
  or reconnect needs it again.
  """

  require Logger

  @grant_ms :timer.minutes(15)
  @key {__MODULE__, :state}

  @doc """
  Reads the configuration (`config :japanese, #{inspect(__MODULE__)}`) and
  turns editing on or off. Called once at startup.
  """
  @spec setup() :: :enabled | :disabled
  def setup do
    config = Application.get_env(:japanese, __MODULE__, [])
    lexicon_url = Application.get_env(:japanese, Japanese.Lexicon, [])[:url]

    case load(config, lexicon_url) do
      {:ok, state} ->
        :persistent_term.put(@key, state)
        Logger.info("Keyword editing is on, for origin #{state.origin}")
        :enabled

      :disabled ->
        :persistent_term.put(@key, nil)
        :disabled

      {:error, problem} ->
        :persistent_term.put(@key, nil)
        Logger.warning("Keyword editing is off: #{problem}")
        :disabled
    end
  end

  @doc false
  # The state for `config`, without side effects.
  def load(config, lexicon_url) do
    paths = {config[:token_file], config[:unlock_file], config[:origin]}

    case paths do
      {token, unlock, origin}
      when token in [nil, ""] and unlock in [nil, ""] and origin in [nil, ""] ->
        :disabled

      {token_file, unlock_file, origin} ->
        with {:ok, token} <- secret(token_file, "JPDBALT_KEYWORD_TOKEN_FILE", :token),
             {:ok, unlock} <- secret(unlock_file, "JPDBALT_EDITOR_UNLOCK_FILE", :passphrase),
             :ok <- distinct(token, unlock),
             {:ok, origin} <- origin(origin),
             :ok <- upstream(lexicon_url) do
          {:ok,
           %{
             token: token,
             unlock_hash: :crypto.hash(:sha256, unlock),
             origin: origin,
             grant_ms: min(config[:grant_ms] || @grant_ms, @grant_ms)
           }}
        end
    end
  end

  @doc "Whether keyword editing is on."
  @spec enabled?() :: boolean()
  def enabled?, do: state() != nil

  @doc "The only `Origin` the LiveView socket accepts, or nil when editing is off."
  @spec origin() :: String.t() | nil
  def origin, do: state() && state().origin

  @doc """
  Whether `phrase` is the unlock passphrase, exactly as typed (constant
  time). Anything that couldn't be a passphrase is not compared.
  """
  @spec unlock?(term()) :: boolean()
  def unlock?(phrase) when is_binary(phrase) do
    case state() do
      %{unlock_hash: hash} ->
        passphrase?(phrase) and
          Plug.Crypto.secure_compare(:crypto.hash(:sha256, phrase), hash)

      nil ->
        false
    end
  end

  def unlock?(_secret), do: false

  @doc "How long an unlock lasts, in milliseconds."
  @spec grant_ms() :: pos_integer()
  def grant_ms, do: (state() || %{grant_ms: @grant_ms}).grant_ms

  @doc false
  # For Japanese.Lexicon's requests to jpdbalt only.
  def token, do: state() && state().token

  defp state, do: :persistent_term.get(@key, nil)

  defp secret(path, name, _kind) when path in [nil, ""], do: {:error, "#{name} is not set"}

  defp secret(path, name, kind) do
    private? = fn -> private_file?(path) end

    with true <-
           credential?(path, System.get_env("CREDENTIALS_DIRECTORY"), &File.lstat/1) ||
             private?.() || {:error, "#{name} is readable by others"},
         {:ok, contents} <- read(path, kind) do
      parse(contents, name, kind)
    else
      {:error, problem} when is_binary(problem) -> {:error, problem}
      _ -> {:error, "#{name} can't be read"}
    end
  end

  @max_passphrase 256

  # A passphrase file is read only as far as the longest valid one, plus a
  # line break and a byte to tell it is too long.
  defp read(path, :token), do: File.read(path)

  defp read(path, :passphrase) do
    File.open(path, [:read, :binary], fn file ->
      case IO.binread(file, @max_passphrase + 3) do
        data when is_binary(data) -> data
        _eof_or_error -> ""
      end
    end)
  end

  defp parse(contents, name, :token) do
    token = String.replace_suffix(contents, "\n", "")

    if Regex.match?(~r/\A[A-Za-z0-9_-]{32,}\z/, token),
      do: {:ok, token},
      else: {:error, "#{name} is not a token (32 or more of A-Z a-z 0-9 - _)"}
  end

  defp parse(contents, name, :passphrase) do
    phrase =
      cond do
        String.ends_with?(contents, "\r\n") -> binary_part(contents, 0, byte_size(contents) - 2)
        String.ends_with?(contents, "\n") -> binary_part(contents, 0, byte_size(contents) - 1)
        true -> contents
      end

    if passphrase?(phrase),
      do: {:ok, phrase},
      else: {:error, "#{name} is not a passphrase (one line of text, at most 256 bytes)"}
  end

  @doc false
  # One line of text, not blank, ≤256 bytes, as is: no trimming or other
  # changes, so the file and what's typed must match byte for byte.
  def passphrase?(phrase) when is_binary(phrase) do
    byte_size(phrase) <= @max_passphrase and String.valid?(phrase) and
      String.trim(phrase) != "" and not Regex.match?(~r/[\p{Cc}\p{Zl}\p{Zp}]/u, phrase)
  end

  def passphrase?(_phrase), do: false

  # A regular file no one else can read (the rule for any other path).
  defp private_file?(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} -> Bitwise.band(mode, 0o077) == 0
      {:ok, _} -> {:error, :not_regular}
      {:error, _} = error -> error
    end
  end

  @credentials "/run/credentials/japanese-immersion.service"

  @doc false
  # A systemd credential (LoadCredential=) of this service: systemd makes
  # them root:root 0440 in a root-only directory and lets the service read
  # them, so the trusted directory, not the file's group bits, keeps them
  # private. Only the exact path, with CREDENTIALS_DIRECTORY saying so byte
  # for byte, and nothing on the way a symlink. `lstat` is File.lstat/1.
  def credential?(path, credentials_directory, lstat) do
    with @credentials <- credentials_directory,
         @credentials <> "/" <> basename <- path,
         true <- basename not in ["", ".", ".."] and not String.contains?(basename, ["/", <<0>>]),
         true <- root_dir?(lstat.("/run"), :not_writable),
         true <- root_dir?(lstat.("/run/credentials"), :not_writable),
         true <- root_dir?(lstat.(@credentials), :service),
         {:ok, %File.Stat{type: :regular, uid: 0, gid: 0, mode: mode}} <- lstat.(path) do
      Bitwise.band(mode, 0o7777) == 0o440
    else
      _ -> false
    end
  end

  defp root_dir?({:ok, %File.Stat{type: :directory, uid: 0, mode: mode}}, :not_writable),
    do: Bitwise.band(mode, 0o022) == 0

  defp root_dir?({:ok, %File.Stat{type: :directory, uid: 0, gid: 0, mode: mode}}, :service),
    do: Bitwise.band(mode, 0o7777) in [0o500, 0o550]

  defp root_dir?(_stat, _rule), do: false

  defp distinct(same, same),
    do: {:error, "the keyword token and the unlock passphrase are the same"}

  defp distinct(_token, _unlock), do: :ok

  defp origin(origin) when origin in [nil, ""], do: {:error, "JPDBALT_EDITOR_ORIGIN is not set"}

  defp origin(origin) do
    uri = URI.parse(origin)

    canonical? =
      uri.scheme in ["https", "http"] and is_binary(uri.host) and uri.host != "" and
        uri.userinfo == nil and uri.path == nil and uri.query == nil and uri.fragment == nil and
        uri.host == String.downcase(uri.host) and URI.to_string(uri) == origin

    cond do
      not canonical? ->
        {:error, "JPDBALT_EDITOR_ORIGIN is not an origin like https://host"}

      uri.scheme == "http" and not loopback?(uri.host) ->
        {:error, "JPDBALT_EDITOR_ORIGIN is HTTP"}

      true ->
        {:ok, origin}
    end
  end

  defp upstream(url) when url in [nil, ""], do: {:error, "JPDBALT_URL is off"}

  defp upstream(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host, userinfo: nil} when is_binary(host) and host != "" ->
        :ok

      %URI{scheme: "http", host: host, userinfo: nil} when is_binary(host) ->
        if loopback?(host), do: :ok, else: {:error, "JPDBALT_URL is HTTP to a non-loopback host"}

      _ ->
        {:error, "JPDBALT_URL is not HTTPS"}
    end
  end

  # A literal loopback address, not a name that resolves to one.
  defp loopback?(host) do
    case :inet.parse_strict_address(String.to_charlist(host)) do
      {:ok, {127, _, _, _}} -> true
      {:ok, {0, 0, 0, 0, 0, 0, 0, 1}} -> true
      _ -> false
    end
  end
end
