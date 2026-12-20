
-module(pastry_simulator).

-export([main/2]).


%% ============================================================
%% MAIN
%% ============================================================

main(NumNodes, NumRequests)
    when is_integer(NumNodes), NumNodes >= 3,
         is_integer(NumRequests), NumRequests >= 1 ->

    io:format("====================================~n"),
    io:format("          PASTRY OVERLAY SIMULATOR~n"),
    io:format("====================================~n"),
    io:format("Number of nodes: ~p~n", [NumNodes]),
    io:format("Requests per node: ~p~n~n", [NumRequests]),

    {Peers, Pids} = start_network(NumNodes),

    try
        io:format("~nNormal network initialization completed.~n"),

        inspect_network(Peers),
        test_key_value(Pids),
        run_normal_workload(Pids, NumRequests),
        pastry_validation:run(Pids),
        run_node_failure_test(Pids),
        run_temporary_connection_test(Pids),
        run_permanent_connection_test(Pids),

        io:format("~nSimulation execution completed.~n"),
        ok
    after
        io:format("~nStopping peer actors...~n"),
        stop_peers(Peers)
    end;

main(NumNodes, NumRequests) ->
    erlang:error({invalid_arguments, NumNodes, NumRequests}).


%% ============================================================
%% START NETWORK
%% ============================================================

start_network(NumNodes) ->

    io:format("Starting Pastry bootstrap node...~n"),

    BootstrapPid = spawn(
        pastry_node,
        start,
        [1, self()]
    ),

    receive
        {peer_started, 1, BootstrapPid} ->
            io:format("Bootstrap peer 1 started.~n")
    after 3000 ->
        error(bootstrap_start_timeout)
    end,

    Peers0 = [{1, BootstrapPid}],
    Pids0 = #{1 => BootstrapPid},

    {Peers, Pids} = join_remaining(
        2,
        NumNodes,
        BootstrapPid,
        Peers0,
        Pids0
    ),

    io:format("~nAll peer joins completed.~n"),
    io:format("Total peers: ~p~n", [length(Peers)]),

    {Peers, Pids}.


%% ============================================================
%% JOIN REMAINING PEERS
%% ============================================================

join_remaining(Current, Maximum, _BootstrapPid, Peers, Pids)
    when Current > Maximum ->

    {Peers, Pids};

join_remaining(Current, Maximum, BootstrapPid, Peers, Pids) ->

    io:format("~nJoining peer ~p...~n", [Current]),

    JoinPid = spawn(
        pastry_node,
        start,
        [Current, self()]
    ),

    receive
        {peer_started, Current, JoinPid} ->
            ok
    after 3000 ->
        error({peer_start_timeout, Current})
    end,

    Ref = make_ref(),

    JoinPid ! {
        begin_join,
        BootstrapPid,
        JoinPid,
        Current,
        Ref,
        self()
    },

    ExistingPeers = receive
        {join_initialized, Current, Ref, PeerCount} ->

            io:format(
                "Peer ~p initialized. Known existing peers: ~p~n",
                [Current, PeerCount]
            ),

            PeerCount

    after 5000 ->
        error({join_timeout, Current})
    end,

    wait_for_peer_updates(ExistingPeers, Ref),

    io:format("Peer ~p successfully joined.~n", [Current]),

    NewPeers = Peers ++ [{Current, JoinPid}],
    NewPids = maps:put(Current, JoinPid, Pids),

    join_remaining(
        Current + 1,
        Maximum,
        BootstrapPid,
        NewPeers,
        NewPids
    ).


%% ============================================================
%% WAIT FOR ANNOUNCEMENTS
%% ============================================================

wait_for_peer_updates(0, _Ref) ->
    ok;

wait_for_peer_updates(Remaining, Ref) ->

    receive
        {peer_updated, _PeerId, Ref} ->
            wait_for_peer_updates(Remaining - 1, Ref)

    after 5000 ->
        error({peer_update_timeout, Remaining})
    end.


%% ============================================================
%% INSPECT NETWORK
%% ============================================================

inspect_network(Peers) ->

    io:format("~n====================================~n"),
    io:format("          PASTRY NETWORK STATE~n"),
    io:format("====================================~n"),

    lists:foreach(
        fun({NodeId, Pid}) ->

            case is_process_alive(Pid) of

                false ->
                    io:format(
                        "~nPeer ~p is not alive.~n",
                        [NodeId]
                    );

                true ->
                    Ref = make_ref(),

                    Pid ! {
                        get_state,
                        self(),
                        Ref
                    },

                    receive
                        {peer_state, Pid, State, Ref} ->

                            RoutingTable = maps:get(
                                routing_table,
                                State
                            ),

                            LeafSet = maps:get(
                                leaf_set,
                                State
                            ),

                            Neighborhood = maps:get(
                                neighborhood_set,
                                State
                            ),

                            KnownNodes = maps:get(
                                known_nodes,
                                State
                            ),

                            io:format("~nPeer ~p:~n", [NodeId]),

                            io:format(
                                "  Routing entries: ~p~n",
                                [maps:size(RoutingTable)]
                            ),

                            io:format(
                                "  Leaf set: ~w~n",
                                [LeafSet]
                            ),

                            io:format(
                                "  Neighborhood: ~w~n",
                                [Neighborhood]
                            ),

                            io:format(
                                "  Known peers: ~p~n",
                                [maps:size(KnownNodes)]
                            )

                    after 2000 ->
                        io:format(
                            "Peer ~p did not respond.~n",
                            [NodeId]
                        )
                    end
            end
        end,
        Peers
    ).


%% ============================================================
%% KEY VALUE TEST
%% ============================================================

test_key_value(Pids) ->

    io:format("~n====================================~n"),
    io:format("       KEY-VALUE STORAGE TEST~n"),
    io:format("====================================~n"),

    Peer1 = maps:get(1, Pids),
    Peer2 = maps:get(2, Pids),

    Key = 3,
    Value = "Hello from Pastry key-value storage",

    io:format("~nStoring a value...~n"),

    PutResult = pastry_application:put(
        Peer1,
        Key,
        Value,
        5000
    ),

    io:format("PUT result: ~p~n", [PutResult]),

    io:format("~nRetrieving the stored value...~n"),

    GetResult = pastry_application:get(
        Peer2,
        Key,
        5000
    ),

    io:format("GET result: ~p~n", [GetResult]),

    case GetResult of

        {{ok, {value, Key, Value}, _Destination}, _Hops} ->
            io:format("KEY-VALUE TEST PASSED!~n");

        _ ->
            io:format("KEY-VALUE TEST FAILED!~n")
    end.


%% ============================================================
%% NORMAL REQUEST WORKLOAD
%% ============================================================

run_normal_workload(Pids, NumRequests) ->

    io:format("~n====================================~n"),
    io:format("       NORMAL REQUEST WORKLOAD~n"),
    io:format("====================================~n"),

    NodeIds = lists:sort(maps:keys(Pids)),
    TotalExpected = length(NodeIds) * NumRequests,

    io:format("Expected requests: ~p~n", [TotalExpected]),
    io:format(
        "Each peer sends one request at each one-second tick.~n"
    ),
    io:format(
        "Requests from different peers are issued concurrently.~n"
    ),

    %% Send the first request from every peer immediately.
    %% The coordinator itself sends the requests; no extra
    %% workload worker processes are spawned.

    FirstPending = send_workload_round(
        Pids,
        NodeIds,
        1,
        #{}
    ),

    %% Schedule the next round exactly one second later.
    case NumRequests > 1 of
        true ->
            erlang:send_after(
                1000,
                self(),
                {workload_next_round, 2}
            );
        false ->
            ok
    end,

    Results = workload_collect_loop(
        Pids,
        NodeIds,
        NumRequests,
        1,
        FirstPending,
        []
    ),

    ActualTotal = length(Results),

    io:format(
        "~nScheduled requests: ~p; collected results: ~p~n",
        [TotalExpected, ActualTotal]
    ),

    case ActualTotal =:= TotalExpected of
        true ->
            io:format(
                "All scheduled workload requests have a result.~n"
            );
        false ->
            io:format(
                "WARNING: workload result count does not match expected count.~n"
            )
    end,

    print_statistics("NORMAL WORKLOAD", Results).


%% ============================================================
%% SEND ONE REQUEST FROM EACH PEER
%% ============================================================

send_workload_round(Pids, NodeIds, RequestNumber, Pending0) ->

    NumNodes = length(NodeIds),

    lists:foldl(
        fun(NodeId, PendingAcc) ->

            Pid = maps:get(NodeId, Pids),

            Key = ((NodeId + RequestNumber - 1) rem NumNodes) + 1,

            Ref = make_ref(),

            Pid ! {
                    generate_request,
                    self(),
                    Ref,
                    Key,
                    "Pastry test message"
                  },

            %% Each request has its own timeout.
            TimerRef = erlang:send_after(
                5000,
                self(),
                {workload_request_timeout, Ref}
            ),

            maps:put(
                Ref,
                {NodeId, Key, TimerRef},
                PendingAcc
            )
        end,
        Pending0,
        NodeIds
    ).


%% ============================================================
%% COLLECT ALL WORKLOAD RESULTS
%% ============================================================

workload_collect_loop(
    _Pids,
    _NodeIds,
    NumRequests,
    Round,
    Pending,
    Results
)
    when Round >= NumRequests, map_size(Pending) =:= 0 ->

    lists:reverse(Results);


workload_collect_loop(
    Pids,
    NodeIds,
    NumRequests,
    Round,
    Pending,
    Results
) ->

    receive

        %% ----------------------------------------
        %% Successful route
        %% ----------------------------------------

        {route_result, Ref, {delivered, Destination, _Message}, Hops} ->

            case maps:take(Ref, Pending) of

                {{NodeId, Key, TimerRef}, RemainingPending} ->

                    erlang:cancel_timer(TimerRef),

                    io:format(
                        "Peer ~p -> Key ~p -> Peer ~p | Hops: ~p~n",
                        [NodeId, Key, Destination, Hops]
                    ),

                    workload_collect_loop(
                        Pids,
                        NodeIds,
                        NumRequests,
                        Round,
                        RemainingPending,
                        [{success, Hops} | Results]
                    );

                error ->
                    %% Ignore duplicate or late replies.
                    workload_collect_loop(
                        Pids,
                        NodeIds,
                        NumRequests,
                        Round,
                        Pending,
                        Results
                    )
            end;


        %% ----------------------------------------
        %% Failed route
        %% ----------------------------------------

        {route_result, Ref, Error, Hops} ->

            case maps:take(Ref, Pending) of

                {{NodeId, Key, TimerRef}, RemainingPending} ->

                    erlang:cancel_timer(TimerRef),

                    io:format(
                        "Peer ~p -> Key ~p FAILED: ~p~n",
                        [NodeId, Key, Error]
                    ),

                    workload_collect_loop(
                        Pids,
                        NodeIds,
                        NumRequests,
                        Round,
                        RemainingPending,
                        [{failure, Hops} | Results]
                    );

                error ->
                    workload_collect_loop(
                        Pids,
                        NodeIds,
                        NumRequests,
                        Round,
                        Pending,
                        Results
                    )
            end;


        %% ----------------------------------------
        %% Request timeout
        %% ----------------------------------------

        {workload_request_timeout, Ref} ->

            case maps:take(Ref, Pending) of

                {{NodeId, Key, _TimerRef}, RemainingPending} ->

                    io:format(
                        "Peer ~p -> Key ~p TIMEOUT~n",
                        [NodeId, Key]
                    ),

                    workload_collect_loop(
                        Pids,
                        NodeIds,
                        NumRequests,
                        Round,
                        RemainingPending,
                        [{failure, 0} | Results]
                    );

                error ->
                    %% Timeout may arrive after a reply was received.
                    workload_collect_loop(
                        Pids,
                        NodeIds,
                        NumRequests,
                        Round,
                        Pending,
                        Results
                    )
            end;


        %% ----------------------------------------
        %% Start next one-second request round
        %% ----------------------------------------

        {workload_next_round, NextRound}
            when NextRound =:= Round + 1 ->

            NextPending = send_workload_round(
                Pids,
                NodeIds,
                NextRound,
                Pending
            ),

            case NextRound < NumRequests of
                true ->
                    erlang:send_after(
                        1000,
                        self(),
                        {workload_next_round, NextRound + 1}
                    );
                false ->
                    ok
            end,

            workload_collect_loop(
                Pids,
                NodeIds,
                NumRequests,
                NextRound,
                NextPending,
                Results
            )

    end.


%% ============================================================
%% NODE CRASH EXPERIMENT
%% ============================================================

run_node_failure_test(Pids) ->

    io:format("~n====================================~n"),
    io:format("       NODE FAILURE EXPERIMENT~n"),
    io:format("====================================~n"),

    FailedNodeId = 3,

    FailedPid = maps:get(FailedNodeId, Pids),

    io:format(
        "~nCrashing peer ~p...~n",
        [FailedNodeId]
    ),

    exit(FailedPid, kill),

    timer:sleep(500),

    io:format(
        "Peer ~p has been terminated.~n",
        [FailedNodeId]
    ),

    io:format(
        "Remaining peers are attempting recovery.~n"
    ),

    timer:sleep(500),

    RemainingPids = maps:remove(
        FailedNodeId,
        Pids
    ),
    test_kv_after_node_failure(RemainingPids, FailedNodeId),
    Results = run_failure_requests(
        RemainingPids,
        FailedNodeId
    ),

    print_statistics("NODE CRASH TEST", Results).


%% ============================================================
%% TEMPORARY CONNECTION FAILURE
%% ============================================================

run_temporary_connection_test(Pids) ->

    io:format("~n====================================~n"),
    io:format("    TEMPORARY CONNECTION FAILURE~n"),
    io:format("====================================~n"),

    NodeA = 1,
    NodeB = 2,

    PidA = maps:get(NodeA, Pids),
    PidB = maps:get(NodeB, Pids),

    io:format(
        "~nDisabling connection between peer ~p and peer ~p.~n",
        [NodeA, NodeB]
    ),

    set_connection(PidA, NodeB, true),
    set_connection(PidB, NodeA, true),

    Results = run_failure_requests(
        Pids,
        NodeA
    ),

    print_statistics(
        "TEMPORARY CONNECTION FAILURE",
        Results
    ),

    io:format("~nRestoring connection...~n"),

    set_connection(PidA, NodeB, false),
    set_connection(PidB, NodeA, false),

    io:format("Connection restored.~n"),

    timer:sleep(200),

    RestoredResults = run_failure_requests(
        Pids,
        NodeA
    ),

    print_statistics(
        "AFTER CONNECTION RESTORATION",
        RestoredResults
    ).


%% ============================================================
%% PERMANENT CONNECTION FAILURE
%% ============================================================

run_permanent_connection_test(Pids) ->

    io:format("~n====================================~n"),
    io:format("    PERMANENT CONNECTION FAILURE~n"),
    io:format("====================================~n"),

    NodeA = 1,
    NodeB = 2,

    PidA = maps:get(NodeA, Pids),
    PidB = maps:get(NodeB, Pids),

    io:format(
        "~nPermanently disabling connection ~p <-> ~p.~n",
        [NodeA, NodeB]
    ),

    set_connection(PidA, NodeB, true),
    set_connection(PidB, NodeA, true),

    Results = run_failure_requests(
        Pids,
        NodeA
    ),

    print_statistics(
        "PERMANENT CONNECTION FAILURE",
        Results
    ),

    io:format(
        "~nConnection remains disabled for the rest of the experiment.~n"
    ).


%% ============================================================
%% UPDATE CONNECTION STATE
%% ============================================================

set_connection(Pid, PeerId, Failed) ->

    Ref = make_ref(),

    Pid ! {
        set_link_failure,
        PeerId,
        Failed,
        self(),
        Ref
    },

    receive
        {link_failure_updated, _NodeId, PeerId, Failed, Ref} ->
            ok

    after 2000 ->
        io:format(
            "Warning: connection update timed out for peer ~p.~n",
            [PeerId]
        )
    end.


%% ============================================================
%% FAILURE REQUESTS
%% ============================================================

run_failure_requests(Pids, Key) ->

    %% Filter out peers whose processes have crashed.
    LivePids = maps:filter(
        fun(_NodeId, Pid) ->
            is_process_alive(Pid)
        end,
        Pids
    ),

    NodeIds = lists:sort(
        maps:keys(LivePids)
    ),

    io:format(
        "~nTesting requests from ~p live peers.~n",
        [length(NodeIds)]
    ),

    [
        begin
            Pid = maps:get(NodeId, LivePids),

            Ref = make_ref(),

            Pid ! {
                route,
                self(),
                Ref,
                Key,
                "Failure recovery test"
            },

            receive

                {route_result, Ref, {delivered, Destination, _}, Hops} ->

                    io:format(
                        "Peer ~p -> Key ~p -> Peer ~p | Hops: ~p~n",
                        [NodeId, Key, Destination, Hops]
                    ),

                    {success, Hops};

                {route_result, Ref, Error, Hops} ->

                    io:format(
                        "Peer ~p failed: ~p~n",
                        [NodeId, Error]
                    ),

                    {failure, Hops}

            after 5000 ->

                io:format(
                    "Peer ~p request timed out.~n",
                    [NodeId]
                ),

                {failure, 0}

            end
        end
        || NodeId <- NodeIds
    ].


%% ============================================================
%% STATISTICS
%% ============================================================

print_statistics(Title, Results) ->

    %% Count successful requests.
    SuccessfulHops = [
        Hops
        || {success, Hops} <- Results
    ],

    Successful = length(SuccessfulHops),

    %% Count failed requests.
    Failed = length([
        Result
        || Result = {failure, _} <- Results
    ]),

    TotalRequests = length(Results),

    %% Count hops from successful deliveries only.
    TotalHops = lists:sum(SuccessfulHops),

    AverageHops = case Successful of
        0 ->
            0.0;
        _ ->
            TotalHops / Successful
    end,

    SuccessRate = case TotalRequests of
        0 ->
            0.0;
        _ ->
            Successful * 100 / TotalRequests
    end,

    io:format("~n------------------------------------~n"),
    io:format("~s RESULTS~n", [Title]),
    io:format("------------------------------------~n"),

    io:format("Requests: ~p~n", [TotalRequests]),
    io:format("Successful: ~p~n", [Successful]),
    io:format("Failed: ~p~n", [Failed]),

    io:format(
        "Success rate: ~.2f%~n",
        [SuccessRate]
    ),

    io:format("Total successful hops: ~p~n", [TotalHops]),

    io:format(
        "Average hops per successful request: ~.3f~n",
        [AverageHops]
    ),

    io:format("------------------------------------~n").


%% ============================================================
%% STOP PEERS
%% ============================================================

stop_peers(Peers) ->

    %% Monitor every peer before sending stop messages.
    Monitored = [
        {Pid, erlang:monitor(process, Pid)}
        || {_NodeId, Pid} <- Peers
    ],

    %% Ask all surviving peer actors to stop.
    lists:foreach(
        fun({Pid, _Ref}) ->
            case is_process_alive(Pid) of
                true ->
                    Pid ! stop;
                false ->
                    ok
            end
        end,
        Monitored
    ),

    %% Wait for termination. Kill any actor that does not stop
    %% within the grace period.
    lists:foreach(
        fun({Pid, Ref}) ->
            receive
                {'DOWN', Ref, process, Pid, _Reason} ->
                    ok

            after 2000 ->
                exit(Pid, kill),

                receive
                    {'DOWN', Ref, process, Pid, _Reason2} ->
                        ok
                after 1000 ->
                    erlang:demonitor(Ref, [flush])
                end
            end
        end,
        Monitored
    ),

    ok.

%% ============================================================
%% KEY-VALUE TEST AFTER NODE FAILURE
%% ============================================================

test_kv_after_node_failure(Pids, FailedNodeId) ->

    io:format("~n====================================~n"),
    io:format(" KEY-VALUE RECOVERY AFTER NODE FAILURE~n"),
    io:format("====================================~n"),

    Key = FailedNodeId,
    RequesterId = case maps:is_key(2, Pids) of
        true -> 2;
        false -> hd(lists:sort(maps:keys(Pids)))
    end,

    RequesterPid = maps:get(RequesterId, Pids),

    io:format(
        "Retrieving key ~p after peer ~p crashed, from peer ~p...~n",
        [Key, FailedNodeId, RequesterId]
    ),

    Result = pastry_application:get(
        RequesterPid,
        Key,
        5000
    ),

    io:format("Post-failure GET result: ~p~n", [Result]),

    case Result of
        {{ok, {value, Key, Value}, Destination}, Hops} ->
            io:format(
                "VALUE RECOVERED: ~p at peer ~p, hops=~p~n",
                [Value, Destination, Hops]
            ),
            recovered;

        {{ok, {not_found, Key}, Destination}, Hops} ->
            io:format(
                "VALUE NOT RECOVERED: key ~p not found at peer ~p, hops=~p~n",
                [Key, Destination, Hops]
            ),
            not_recovered;

        Other ->
            io:format("RECOVERY REQUEST ERROR: ~p~n", [Other]),
            error
    end.
