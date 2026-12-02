defmodule JapaneseWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :japanese

  # The session will be stored in the cookie and signed,
  # this means its contents can be read but not tampered with.
  # Set :encryption_salt if you would also like to encrypt it.
  @session_options [
    store: :cookie,
    key: "_japanese_key",
    signing_salt: "Emj2it73",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: [connect_info: [session: @session_options]]

  # Serve at "/" the static files from "priv/static" directory.
  #
  # You should set gzip to true if you are running phx.digest
  # when deploying your static files in production.
  plug Plug.Static,
    at: "/",
    from: :japanese,
    gzip: false,
    only: JapaneseWeb.static_paths()

  if Code.ensure_loaded?(Tidewave) do
    plug Tidewave
  end

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
  end

  plug Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug JapaneseWeb.Router

  # Phoenix dispatches sockets before any plug above, so the keyword
  # editor's Origin check (see Japanese.Lexicon.Editor) wraps the whole
  # endpoint. With editing off, nothing changes (check_origin is false).
  @impl Plug
  def call(conn, opts) do
    if socket_origin_ok?(conn) do
      super(conn, opts)
    else
      conn |> Plug.Conn.send_resp(403, "Forbidden") |> Plug.Conn.halt()
    end
  end

  @doc false
  def socket_origin_ok?(%Plug.Conn{path_info: ["live", transport | _]} = conn)
      when transport in ["websocket", "longpoll"] do
    case Japanese.Lexicon.Editor.origin() do
      nil -> true
      origin -> Plug.Conn.get_req_header(conn, "origin") == [origin]
    end
  end

  def socket_origin_ok?(_conn), do: true
end
