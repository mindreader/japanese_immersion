defmodule Japanese.Lexicon do
  @moduledoc """
  Client for jpdbalt, a local dictionary server (`jpdbalt-server`): JMdict
  words, KANJIDIC/KanjiVG kanji cards, and JPDB frequency ranks.

  Configured by `JPDBALT_URL` (e.g. `http://127.0.0.1:7457`); unset, the
  runtime default is `https://jpdbalt.internal.mcwebsite.net`. Set but empty,
  the in-app dictionary is off and the story page's lookup button opens
  jpdb.io as before.

  Results are jpdbalt's JSON, decoded as string-keyed maps and passed through
  unchanged; `JapaneseWeb.LexiconPanel` renders them. See jpdbalt's
  `docs/http-usage.md` for the routes. A word is identified by its JMdict
  `id`, `%{"seq" => _, "spelling" => _, "reading" => _}`, which `entry/2`
  takes back verbatim.

  jpdbalt answers one request per connection and closes it, so requests send
  `Connection: close` too (see `Japanese.HTTP`), and are never retried: a
  failure means it is down, not a blip.
  """

  require Logger

  @type result :: map()
  @type error :: :not_configured | :not_found | :unavailable | {:bad_request, String.t()}

  # Longest selection worth looking up. jpdbalt matches whole words or set
  # expressions, never sentences; this also keeps the URL far below its
  # 2048-byte request-target cap (a kanji is 9 bytes percent-encoded).
  @max_query_length 40

  # Brackets, quotes, punctuation and spaces that come along with a
  # double-click or a sloppy selection. Not ー (a long vowel, part of words).
  @trim_class "[\\s「」『』（）()［］\\[\\]【】〈〉《》〔〕｛｝{}\"'“”‘’、。，．,.！？!?…‥・：:；;〜~]"
  @trim_re Regex.compile!("^#{@trim_class}+|#{@trim_class}+$", "u")

  @doc "Whether a jpdbalt URL is configured (not opted out)."
  @spec configured?() :: boolean()
  def configured?, do: url() not in [nil, ""]

  @doc """
  Looks `query` up, after `clean_query/1`.

  Options (jpdbalt's `/v1/lookup` parameters):

    * `:mode` - `:auto` (default; words, then a kanji card for a lone kanji,
      then English meanings), `:kanji`, `:meaning`, `:used_in_kanji`
    * `:reading` - only words with this whole reading
    * `:kanji_reading` - with `mode: :kanji`, all of the card's words where
      the kanji itself is read this way (kana or romaji)

  Returns jpdbalt's result, whose `"kind"` is `"shortlist"`, `"entry"`,
  `"kanji"` or `"used_in_kanji"`.
  """
  @spec lookup(String.t(), keyword()) :: {:ok, result()} | {:error, error()}
  def lookup(query, opts \\ []) when is_binary(query) do
    case clean_query(query) do
      {:ok, q} ->
        params =
          [q: q]
          |> put_param(:mode, mode_param(Keyword.get(opts, :mode, :auto)))
          |> put_param(:reading, opts[:reading])
          |> put_param(:kanji_reading, opts[:kanji_reading])

        get("/v1/lookup", params)

      {:error, _} = error ->
        error
    end
  end

  @doc """
  The full entry for one word `id` (from any result), optionally with
  `vocabulary: true`: set expressions and compounds containing it.
  """
  @spec entry(map(), keyword()) :: {:ok, result()} | {:error, error()}
  def entry(%{"seq" => seq, "spelling" => spelling, "reading" => reading}, opts \\ []) do
    get("/v1/entry",
      seq: seq,
      spelling: spelling,
      reading: reading,
      vocabulary: to_string(Keyword.get(opts, :vocabulary, false))
    )
  end

  @doc """
  The personal keyword label set for kanji `glyph` (nil if none), through
  jpdbalt's keyword API with the bearer token of `Japanese.Lexicon.Editor`.
  Errors are `:unavailable` whatever went wrong.
  """
  @spec get_keyword(String.t()) :: {:ok, String.t() | nil} | {:error, :unavailable}
  def get_keyword(glyph), do: keyword_request(:get, glyph, nil)

  @doc "Sets `glyph`'s personal keyword label. See `get_keyword/1`."
  @spec put_keyword(String.t(), String.t()) :: {:ok, String.t() | nil} | {:error, :unavailable}
  def put_keyword(glyph, label) when is_binary(label), do: keyword_request(:put, glyph, label)

  @doc "Removes `glyph`'s personal keyword label. See `get_keyword/1`."
  @spec reset_keyword(String.t()) :: {:ok, String.t() | nil} | {:error, :unavailable}
  def reset_keyword(glyph), do: keyword_request(:delete, glyph, nil)

  @doc """
  Trims brackets, quotes, punctuation and spaces from both ends of a
  selection. Errors with `{:bad_request, _}` when nothing is left or it is
  too long to be a word.
  """
  @spec clean_query(String.t()) :: {:ok, String.t()} | {:error, {:bad_request, String.t()}}
  def clean_query(text) do
    q = Regex.replace(@trim_re, text, "")

    cond do
      q == "" -> {:error, {:bad_request, "Nothing to look up."}}
      String.length(q) > @max_query_length -> {:error, {:bad_request, "Select a single word."}}
      true -> {:ok, q}
    end
  end

  defp get(path, params) do
    if configured?() do
      request(path, params)
    else
      {:error, :not_configured}
    end
  end

  defp request(path, params) do
    case Req.get(url() <> path,
           params: params,
           finch: [name: Japanese.Finch],
           headers: Japanese.HTTP.no_keepalive_headers(),
           # A stopped server refuses the connection at once; a live one
           # answers in milliseconds.
           receive_timeout: 5_000,
           retry: false
         ) do
      {:ok, %Req.Response{status: 200, body: %{} = body}} ->
        {:ok, body}

      {:ok, %Req.Response{status: 404}} ->
        {:error, :not_found}

      {:ok, %Req.Response{status: 400, body: body}} ->
        {:error, {:bad_request, message(body)}}

      {:ok, %Req.Response{status: status, body: body}} ->
        Logger.warning("jpdbalt #{path} returned HTTP #{status}: #{inspect(body)}")
        {:error, :unavailable}

      {:error, exception} ->
        Logger.warning("jpdbalt #{path} failed: #{Exception.message(exception)}")
        {:error, :unavailable}
    end
  end

  # The bearer token goes only to the configured URL: no redirects, and
  # nothing about the request (label, token, body) is logged.
  defp keyword_request(method, glyph, body) do
    token = Japanese.Lexicon.Editor.token()

    if token && configured?() && is_binary(glyph) && String.length(glyph) == 1 do
      content_type = if body, do: [{"content-type", "text/plain; charset=utf-8"}], else: []

      opts = [
        method: method,
        url: url() <> "/v1/keywords",
        params: [glyph: glyph],
        body: body,
        finch: [name: Japanese.Finch],
        headers:
          [{"authorization", "Bearer " <> token}] ++
            content_type ++ Japanese.HTTP.no_keepalive_headers(),
        receive_timeout: 5_000,
        retry: false,
        redirect: false
      ]

      case Req.request(opts) do
        {:ok, %Req.Response{status: 200, body: %{"glyph" => ^glyph, "label" => label}}}
        when is_binary(label) or is_nil(label) ->
          {:ok, label}

        {:ok, %Req.Response{status: status}} ->
          Logger.warning("jpdbalt keyword #{method} returned HTTP #{status}")
          {:error, :unavailable}

        {:error, exception} ->
          Logger.warning("jpdbalt keyword #{method} failed: #{transport_reason(exception)}")
          {:error, :unavailable}
      end
    else
      {:error, :unavailable}
    end
  end

  defp transport_reason(%{reason: reason}) when is_atom(reason), do: reason
  defp transport_reason(exception), do: inspect(exception.__struct__)

  defp message(%{"message" => message}) when is_binary(message), do: message
  defp message(_), do: "jpdbalt rejected the request."

  defp mode_param(:auto), do: nil
  defp mode_param(:kanji), do: "kanji"
  defp mode_param(:meaning), do: "meaning"
  defp mode_param(:used_in_kanji), do: "used-in-kanji"

  defp put_param(params, _key, nil), do: params
  defp put_param(params, key, value), do: params ++ [{key, value}]

  defp url do
    case Application.get_env(:japanese, __MODULE__, [])[:url] do
      nil -> nil
      url -> String.trim_trailing(url, "/")
    end
  end
end
