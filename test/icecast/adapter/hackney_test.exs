defmodule Icecast.Adapter.HackneyTest do
  use ExUnit.Case, async: true

  alias Icecast.Adapter.Hackney
  alias Icecast.Meta

  @moduletag :network

  @stream "http://ice1.somafm.com/lush-128-mp3"
  # 301 to https://somafm.com/, which is an HTML page rather than a stream.
  @redirect "http://somafm.com/"

  describe "adapter options" do
    test "redirects are followed by default" do
      # the location header is followed, and the target is not a stream, so we
      # get past the redirect and then fail on the missing icy-metaint header
      assert {:error, nil} = Hackney.read_meta(@redirect)
    end

    test ":follow_redirect false stops on the redirect" do
      assert {:error, :redirect} = Hackney.read_meta(@redirect, follow_redirect: false)
    end

    test ":max_redirects caps the number of hops" do
      assert {:error, {:max_redirects, 1}} = Hackney.read_meta(@redirect, max_redirects: 0)
    end

    test ":request_timeout limits a stream that keeps sending data too slowly" do
      # each chunk arrives well within :recv_timeout, so only :request_timeout can stop the read
      url = start_slow_stream()

      {elapsed, result} =
        :timer.tc(
          fn -> Hackney.read_meta(url, recv_timeout: 2_000, request_timeout: 300) end,
          :millisecond
        )

      assert {:error, :timeout} = result
      assert elapsed in 250..1_900
    end

    test ":request_timeout can be disabled" do
      assert {:ok, %Meta{}} = Hackney.read_meta(@stream, request_timeout: :infinity)
    end
  end

  describe "hackney options" do
    test "keys outside the adapter options are passed on to hackney" do
      assert {:error, :connect_timeout} = Hackney.read_meta(@stream, connect_timeout: 1)
    end

    test "hackney options and adapter options can be given together" do
      assert {:ok, %Meta{}} =
               Hackney.read_meta(@stream,
                 follow_redirect: true,
                 pool: false,
                 recv_timeout: 5_000
               )
    end
  end

  # Local server sending one byte of audio every 50ms, never reaching the metadata block.
  defp start_slow_stream() do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)

    start_supervised!(
      {Task,
       fn ->
         {:ok, socket} = :gen_tcp.accept(listen)
         {:ok, _request} = :gen_tcp.recv(socket, 0)
         :ok = :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\nicy-metaint: 16000\r\n\r\n")
         send_slowly(socket)
       end}
    )

    "http://127.0.0.1:#{port}/"
  end

  defp send_slowly(socket) do
    case :gen_tcp.send(socket, "a") do
      :ok ->
        Process.sleep(50)
        send_slowly(socket)

      {:error, _} ->
        :ok
    end
  end
end
