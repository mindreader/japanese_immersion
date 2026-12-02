defmodule JapaneseWeb.SocketOriginTest do
  # Through the real endpoint, as a socket request arrives.
  use JapaneseWeb.ConnCase, async: false

  import Japanese.EditorFixtures

  @moduletag :tmp_dir

  defp socket_request(path, origins) do
    conn =
      Enum.reduce(origins, build_conn(), &Plug.Conn.prepend_req_headers(&2, [{"origin", &1}]))

    get(conn, path)
  end

  test "editing off: any origin, as before" do
    for path <- ["/live/websocket", "/live/longpoll"],
        origins <- [[], ["https://evil.example"]] do
      assert socket_request(path, origins).status != 403
    end
  end

  test "editing on: exactly one Origin, the configured one", %{tmp_dir: dir} do
    enable_editor!(dir)

    for path <- ["/live/websocket", "/live/longpoll", "/live/longpoll?vsn=2.0.0"] do
      assert socket_request(path, [origin()]).status != 403

      for origins <- [
            [],
            ["https://evil.example"],
            ["http://127.0.0.1:4002/"],
            ["http://localhost:4002"],
            [origin(), origin()],
            [origin(), "https://evil.example"]
          ] do
        conn = socket_request(path, origins)
        assert conn.status == 403, "#{path} #{inspect(origins)}"
        assert conn.halted
      end
    end

    # Pages are not sockets.
    assert get(build_conn(), "/").status != 403
  end
end
