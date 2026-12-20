-module(pastry_node).

-export([start/2, loop/1]).

-define(LEAF_SIZE, 4).
-define(NEIGHBORHOOD_SIZE, 4).
-define(ID_SPACE, 65536).

%% ============================================================
%% START PEER
%% ============================================================

start(NodeId, Coordinator)
    when is_integer(NodeId),
         NodeId >= 0,
         NodeId < ?ID_SPACE ->

    State = #{
        id => NodeId,
        routing_table => #{},
        leaf_set => #{smaller => [], larger => []},
        neighborhood_set => [],
        known_nodes => #{NodeId => self()},
        storage => #{},
        alive => true,
        monitors => #{},
        failed_links => []
    },

    Coordinator ! {peer_started, NodeId, self()},
    loop(State).


%% ============================================================
%% MAIN ACTOR LOOP
%% ============================================================

loop(State) ->

    receive

        %% ----------------------------------------------------
        %% INITIAL CONFIGURATION
        %% ----------------------------------------------------

        {configure, RoutingTable, LeafSet, KnownNodes, Sender} ->

            NewState = State#{
                routing_table => RoutingTable,
                leaf_set => LeafSet,
                known_nodes => KnownNodes
            },

            Sender ! {configured, maps:get(id, State)},
            loop(monitor_known_peers(NewState));


        %% ----------------------------------------------------
        %% JOIN PROTOCOL
        %% ----------------------------------------------------

        {begin_join, BootstrapPid, JoinPid, JoinId, Ref, Coordinator} ->

            BootstrapPid ! {
                join_request,
                JoinPid,
                JoinId,
                Ref,
                Coordinator,
                []
            },

            loop(State);


        {join_request, JoinPid, JoinId, Ref, Coordinator, Path} ->

            handle_join_request(
                State,
                JoinPid,
                JoinId,
                Ref,
                Coordinator,
                Path
            ),

            loop(State);


        {join_forward, JoinPid, JoinId, Ref, Coordinator, Path} ->

            handle_join_request(
                State,
                JoinPid,
                JoinId,
                Ref,
                Coordinator,
                Path
            ),

            loop(State);


        {join_path, Ref, Path, Coordinator} ->

            initialize_joining_peer(State, Ref, Path, Coordinator);


        %% Existing peer requests state during second-stage join.

        {join_state_request, JoinId, JoinPid, Ref} ->

            send_peer_state(
                State,
                JoinId,
                JoinPid,
                Ref,
                join_state_response
            ),

            loop(State);


        %% Joining peer receives second-stage state information.

        {join_state_response, PeerId, PeerPid, PeerState, _Ref} ->

            NewState = merge_received_peer_state(
                State,
                PeerId,
                PeerPid,
                PeerState
            ),

            loop(NewState);


        %% ----------------------------------------------------
        %% ANNOUNCEMENT FROM NEW PEER
        %% ----------------------------------------------------

        {announce_peer, NewId, NewPid, NewRoutingTable,
         NewLeafSet, NewNeighborhoodSet, NewKnownNodes,
         Ref, Coordinator} ->

            NewState = update_peer_information(
                State,
                NewId,
                NewPid,
                NewRoutingTable,
                NewLeafSet,
                NewNeighborhoodSet,
                NewKnownNodes
            ),

            Coordinator ! {
                peer_updated,
                maps:get(id, State),
                Ref
            },

            loop(NewState);


        %% ----------------------------------------------------
        %% FAILURE REPAIR STATE EXCHANGE
        %% ----------------------------------------------------

        {repair_state_request, RequesterId, RequesterPid, Ref} ->

            send_peer_state(
                State,
                RequesterId,
                RequesterPid,
                Ref,
                repair_state_response
            ),

            loop(State);


        {repair_state_response, PeerId, PeerPid, PeerState, _Ref} ->

            NewState = merge_received_peer_state(
                State,
                PeerId,
                PeerPid,
                PeerState
            ),

            loop(NewState);


        %% ----------------------------------------------------
        %% CONNECTION FAILURE SIMULATION
        %% ----------------------------------------------------

        {set_link_failure, PeerId, Failed, Sender, Ref} ->

            FailedLinks = maps:get(failed_links, State),

            NewFailedLinks = case Failed of

                true ->
                    lists:usort([PeerId | FailedLinks]);

                false ->
                    lists:delete(PeerId, FailedLinks)

            end,

            NewState = State#{
                failed_links => NewFailedLinks
            },

            Sender ! {
                link_failure_updated,
                maps:get(id, State),
                PeerId,
                Failed,
                Ref
            },

            loop(NewState);


        %% ----------------------------------------------------
        %% PEER FAILURE DETECTION
        %% ----------------------------------------------------

        {'DOWN', MonitorRef, process, _Pid, Reason} ->

            Monitors = maps:get(monitors, State),

            case maps:take(MonitorRef, Monitors) of

                error ->
                    loop(State);

                {FailedPeerId, RemainingMonitors} ->

                    io:format(
                        "Peer ~p detected failure of peer ~p. Reason: ~p~n",
                        [
                            maps:get(id, State),
                            FailedPeerId,
                            Reason
                        ]
                    ),

                    NewState = remove_failed_peer(
                        State#{monitors => RemainingMonitors},
                        FailedPeerId
                    ),

                    %% Ask surviving known peers for state information.

                    request_repair_information(NewState),

                    loop(NewState)

            end;


        %% ----------------------------------------------------
        %% PING
        %% ----------------------------------------------------

        {ping, Sender, Ref} ->

            Sender ! {
                pong,
                maps:get(id, State),
                Ref
            },

            loop(State);


        %% ----------------------------------------------------
        %% STATE INSPECTION
        %% ----------------------------------------------------

        {get_state, Sender, Ref} ->

            Sender ! {
                peer_state,
                self(),
                State,
                Ref
            },

            loop(State);


        %% ----------------------------------------------------
        %% NORMAL ROUTING
        %% ----------------------------------------------------

        {generate_request, Coordinator, Ref, Key, Payload} ->

            route_message(
                State,
                Coordinator,
                Ref,
                Key,
                Payload,
                0,
                []
            ),

            loop(State);


        {route, OriginPid, Ref, Key, Payload} ->

            route_message(
                State,
                OriginPid,
                Ref,
                Key,
                Payload,
                0,
                []
            ),

            loop(State);


        {forward, OriginPid, Ref, Key, Payload, Hops, Visited} ->

            route_message(
                State,
                OriginPid,
                Ref,
                Key,
                Payload,
                Hops,
                Visited
            ),

            loop(State);


        {forward, OriginPid, Ref, Key, Payload, Hops} ->

            route_message(
                State,
                OriginPid,
                Ref,
                Key,
                Payload,
                Hops,
                []
            ),

            loop(State);


        %% ----------------------------------------------------
        %% KEY-VALUE APPLICATION
        %% ----------------------------------------------------

        {kv_request, OriginPid, Ref, Key, Operation} ->

            NewState = route_kv_request(
                State,
                OriginPid,
                Ref,
                Key,
                Operation,
                0,
                []
            ),

            loop(NewState);


        {kv_forward, OriginPid, Ref, Key, Operation, Hops, Visited} ->

            NewState = route_kv_request(
                State,
                OriginPid,
                Ref,
                Key,
                Operation,
                Hops,
                Visited
            ),

            loop(NewState);


        {kv_forward, OriginPid, Ref, Key, Operation, Hops} ->

            NewState = route_kv_request(
                State,
                OriginPid,
                Ref,
                Key,
                Operation,
                Hops,
                []
            ),

            loop(NewState);


        %% ----------------------------------------------------
        %% STOP
        %% ----------------------------------------------------

        stop ->
            ok;


        _Other ->
            loop(State)

    end.


%% ============================================================
%% JOIN REQUEST HANDLING
%% ============================================================

handle_join_request(
    State,
    JoinPid,
    JoinId,
    Ref,
    Coordinator,
    Path
) ->

    NodeId = maps:get(id, State),

    Snapshot = make_peer_snapshot(State),

    NewPath = [Snapshot | Path],

    VisitedIds = [
        maps:get(id, Entry)
        || Entry <- NewPath
    ],

    NextHop = pastry_routing:next_hop(
        NodeId,
        JoinId,
        maps:get(routing_table, State),
        maps:get(leaf_set, State),
        maps:get(neighborhood_set, State)
    ),

    case NextHop of

        NodeId ->

            JoinPid ! {
                join_path,
                Ref,
                lists:reverse(NewPath),
                Coordinator
            };

        _ ->

            case lists:member(NextHop, VisitedIds) of

                true ->

                    JoinPid ! {
                        join_path,
                        Ref,
                        lists:reverse(NewPath),
                        Coordinator
                    };

                false ->

                    case is_available_peer(
                        NextHop,
                        State,
                        VisitedIds
                    ) of

                        true ->

                            NextPid = maps:get(
                                NextHop,
                                maps:get(known_nodes, State)
                            ),

                            NextPid ! {
                                join_forward,
                                JoinPid,
                                JoinId,
                                Ref,
                                Coordinator,
                                NewPath
                            };

                        false ->

                            JoinPid ! {
                                join_path,
                                Ref,
                                lists:reverse(NewPath),
                                Coordinator
                            }

                    end

            end

    end.


%% ============================================================
%% INITIALIZE JOINING PEER
%% ============================================================

initialize_joining_peer(State, Ref, Path, Coordinator) ->

    NodeId = maps:get(id, State),

    case Path of

        [] ->

            Coordinator ! {
                join_failed,
                NodeId,
                Ref,
                empty_join_path
            },

            loop(State);

        _ ->

            %% Collect process references from all path snapshots.

            CandidateNodes0 = lists:foldl(
                fun(Snapshot, Acc) ->

                    SnapshotKnown = maps:get(
                        known_nodes,
                        Snapshot,
                        #{}
                    ),

                    maps:merge(Acc, SnapshotKnown)

                end,
                #{},
                Path
            ),

            CandidateNodes1 = lists:foldl(
                fun(Snapshot, Acc) ->

                    PeerId = maps:get(id, Snapshot),
                    PeerPid = maps:get(pid, Snapshot),

                    maps:put(PeerId, PeerPid, Acc)

                end,
                CandidateNodes0,
                Path
            ),

            CandidateNodes = maps:put(
                NodeId,
                self(),
                CandidateNodes1
            ),

            %% The first path node is the bootstrap-side node.
            %% The last path node is the closest existing node.

            FirstSnapshot = hd(Path),
            LastSnapshot = lists:last(Path),

            %% Neighborhood set from bootstrap-side node.

            FirstId = maps:get(id, FirstSnapshot),

            FirstNeighborhood = maps:get(
                neighborhood_set,
                FirstSnapshot,
                []
            ),

            NeighborhoodCandidates = lists:usort(
                [FirstId | FirstNeighborhood]
            ),

            ValidNeighborhoodCandidates = [
                Id
                || Id <- NeighborhoodCandidates,
                   Id =/= NodeId,
                   maps:is_key(Id, CandidateNodes)
            ],

            NeighborhoodSet = build_neighborhood_set(
                NodeId,
                ValidNeighborhoodCandidates,
                ?NEIGHBORHOOD_SIZE
            ),

            %% Leaf set from closest existing node.

            LastId = maps:get(id, LastSnapshot),

            LastLeafSet = maps:get(
                leaf_set,
                LastSnapshot,
                #{}
            ),

            LastLeafCandidates = lists:usort(
                [LastId] ++
                maps:get(smaller, LastLeafSet, []) ++
                maps:get(larger, LastLeafSet, [])
            ),

            ValidLeafCandidates = [
                Id
                || Id <- LastLeafCandidates,
                   Id =/= NodeId,
                   maps:is_key(Id, CandidateNodes)
            ],

            LeafSet = pastry_routing:build_leaf_set(
                NodeId,
                ValidLeafCandidates,
                ?LEAF_SIZE
            ),

            %% Routing table row i from path node i.

            RoutingTable = lists:foldl(
                fun({Row, Snapshot}, Acc) ->

                    SnapshotTable = maps:get(
                        routing_table,
                        Snapshot,
                        #{}
                    ),

                    RowEntries = maps:filter(
                        fun({EntryRow, _Digit}, PeerId) ->

                            EntryRow =:= Row
                                andalso
                            maps:is_key(PeerId, CandidateNodes)

                        end,
                        SnapshotTable
                    ),

                    maps:merge(Acc, RowEntries)

                end,
                #{},
                lists:zip(
                    lists:seq(0, length(Path) - 1),
                    Path
                )
            ),

            InitialState = State#{
                routing_table => RoutingTable,
                leaf_set => LeafSet,
                neighborhood_set => NeighborhoodSet,
                known_nodes => CandidateNodes
            },

            %% Second-stage join:
            %% Request state from discovered peers.

            ExchangedState = exchange_join_state(
                InitialState,
                Ref
            ),

            %% Rebuild local tables using information received.

            FinalState = rebuild_local_state(ExchangedState),

            MonitoredState = monitor_known_peers(FinalState),

            %% Announce the new peer to all peers in its local state.

            AnnouncedPeers = announce_joining_peer(
                MonitoredState,
                Ref,
                Coordinator
            ),

            Coordinator ! {
                join_initialized,
                NodeId,
                Ref,
                AnnouncedPeers
            },

            loop(MonitoredState)

    end.


%% ============================================================
%% SECOND-STAGE JOIN STATE EXCHANGE
%% ============================================================

exchange_join_state(State, Ref) ->

    NodeId = maps:get(id, State),

    KnownNodes = maps:get(known_nodes, State),

    PeerIds = [
        Id
        || Id <- maps:keys(KnownNodes),
           Id =/= NodeId
    ],

    Requests = [

        begin

            PeerPid = maps:get(PeerId, KnownNodes),

            case is_process_alive(PeerPid) of

                true ->

                    PeerPid ! {
                        join_state_request,
                        NodeId,
                        self(),
                        Ref
                    },

                    PeerId;

                false ->
                    undefined

            end

        end

        || PeerId <- PeerIds

    ],

    Expected = length([
        Id || Id <- Requests, Id =/= undefined
    ]),

    collect_join_state(
        State,
        Ref,
        Expected
    ).


collect_join_state(State, _Ref, 0) ->
    State;

collect_join_state(State, Ref, Remaining) ->

    receive

        {join_state_response, PeerId, PeerPid, PeerState, Ref} ->

            NewState = merge_received_peer_state(
                State,
                PeerId,
                PeerPid,
                PeerState
            ),

            collect_join_state(
                NewState,
                Ref,
                Remaining - 1
            )

    after 1500 ->

        %% Continue with the state already received.
        State

    end.


%% ============================================================
%% PEER STATE EXCHANGE
%% ============================================================

make_peer_snapshot(State) ->

    #{
        id => maps:get(id, State),
        pid => self(),
        routing_table => maps:get(routing_table, State),
        leaf_set => maps:get(leaf_set, State),
        neighborhood_set => maps:get(neighborhood_set, State),
        known_nodes => maps:get(known_nodes, State)
    }.


send_peer_state(State, _RequesterId, RequesterPid, Ref, MessageType) ->

    Snapshot = make_peer_snapshot(State),

    RequesterPid ! {
        MessageType,
        maps:get(id, State),
        self(),
        Snapshot,
        Ref
    }.


merge_received_peer_state(State, PeerId, PeerPid, PeerState) ->

    OldKnownNodes = maps:get(known_nodes, State),

    PeerKnownNodes = maps:get(
        known_nodes,
        PeerState,
        #{}
    ),

    CandidateNodes0 = maps:merge(
        OldKnownNodes,
        PeerKnownNodes
    ),

    CandidateNodes = maps:put(
        PeerId,
        PeerPid,
        CandidateNodes0
    ),

    rebuild_local_state(
        State#{known_nodes => CandidateNodes}
    ).


%% ============================================================
%% ANNOUNCE JOINING PEER
%% ============================================================

announce_joining_peer(State, Ref, Coordinator) ->

    NodeId = maps:get(id, State),

    KnownNodes = maps:get(known_nodes, State),

    RoutingTable = maps:get(routing_table, State),
    LeafSet = maps:get(leaf_set, State),
    NeighborhoodSet = maps:get(neighborhood_set, State),

    maps:fold(

        fun(PeerId, PeerPid, Count) ->

            case PeerId =:= NodeId of

                true ->
                    Count;

                false ->

                    case is_process_alive(PeerPid) of

                        true ->

                            PeerPid ! {
                                announce_peer,
                                NodeId,
                                self(),
                                RoutingTable,
                                LeafSet,
                                NeighborhoodSet,
                                KnownNodes,
                                Ref,
                                Coordinator
                            },

                            Count + 1;

                        false ->
                            Count

                    end

            end

        end,
        0,
        KnownNodes
    ).


%% ============================================================
%% UPDATE PEER INFORMATION
%% ============================================================

update_peer_information(
    State,
    NewId,
    NewPid,
    NewRoutingTable,
    NewLeafSet,
    NewNeighborhoodSet,
    NewKnownNodes
) ->

    OldKnownNodes = maps:get(known_nodes, State),

    CandidateNodes0 = maps:merge(
        OldKnownNodes,
        NewKnownNodes
    ),

    CandidateNodes = maps:put(
        NewId,
        NewPid,
        CandidateNodes0
    ),

    AdvertisedIds = lists:usort(
        [NewId] ++
        maps:values(NewRoutingTable) ++
        maps:get(smaller, NewLeafSet, []) ++
        maps:get(larger, NewLeafSet, []) ++
        NewNeighborhoodSet
    ),

    ValidIds = [
        Id
        || Id <- AdvertisedIds,
           maps:is_key(Id, CandidateNodes)
    ],

    UpdatedNodes = maps:with(
        lists:usort(
            maps:keys(OldKnownNodes) ++ ValidIds
        ),
        CandidateNodes
    ),

    NewState = rebuild_local_state(
        State#{known_nodes => UpdatedNodes}
    ),

    monitor_known_peers(NewState).


%% ============================================================
%% REBUILD LOCAL PASTRY STATE
%% ============================================================

rebuild_local_state(State) ->

    NodeId = maps:get(id, State),

    KnownNodes = maps:get(known_nodes, State),

    CandidateIds = [
        Id
        || {Id, Pid} <- maps:to_list(KnownNodes),
           Id =/= NodeId,
           is_process_alive(Pid),
           not lists:member(
               Id,
               maps:get(failed_links, State)
           )
    ],

    LeafSet = pastry_routing:build_leaf_set(
        NodeId,
        CandidateIds,
        ?LEAF_SIZE
    ),

    RoutingTable = pastry_routing:build_routing_table(
        NodeId,
        CandidateIds
    ),

    NeighborhoodSet = build_neighborhood_set(
        NodeId,
        CandidateIds,
        ?NEIGHBORHOOD_SIZE
    ),

    LocalKnownNodes = trim_known_nodes(
        NodeId,
        KnownNodes,
        RoutingTable,
        LeafSet,
        NeighborhoodSet
    ),

    State#{
        known_nodes => LocalKnownNodes,
        leaf_set => LeafSet,
        routing_table => RoutingTable,
        neighborhood_set => NeighborhoodSet
    }.


%% ============================================================
%% MONITOR KNOWN PEERS
%% ============================================================

monitor_known_peers(State) ->

    NodeId = maps:get(id, State),

    KnownNodes = maps:get(known_nodes, State),

    ExistingMonitors = maps:get(monitors, State),

    NewMonitors = maps:fold(

        fun(PeerId, PeerPid, Acc) ->

            case PeerId =:= NodeId of

                true ->
                    Acc;

                false ->

                    AlreadyMonitored = lists:member(
                        PeerId,
                        maps:values(Acc)
                    ),

                    case AlreadyMonitored of

                        true ->
                            Acc;

                        false ->

                            case is_process_alive(PeerPid) of

                                true ->

                                    MonitorRef = monitor(
                                        process,
                                        PeerPid
                                    ),

                                    maps:put(
                                        MonitorRef,
                                        PeerId,
                                        Acc
                                    );

                                false ->
                                    Acc

                            end

                    end

            end

        end,
        ExistingMonitors,
        KnownNodes
    ),

    State#{monitors => NewMonitors}.


%% ============================================================
%% REMOVE FAILED PEER
%% ============================================================

remove_failed_peer(State, FailedPeerId) ->

    OldKnownNodes = maps:get(known_nodes, State),

    CandidateNodes = maps:remove(
        FailedPeerId,
        OldKnownNodes
    ),

    FailedLinks = lists:delete(
        FailedPeerId,
        maps:get(failed_links, State)
    ),

    NewState = State#{
        known_nodes => CandidateNodes,
        failed_links => FailedLinks
    },

    %% Rebuild immediately using surviving local information.
    RebuiltState = rebuild_local_state(NewState),

    %% Monitor any newly discovered surviving peers.
    monitor_known_peers(RebuiltState).


%% ============================================================
%% REQUEST REPAIR INFORMATION FROM SURVIVING PEERS
%% ============================================================

request_repair_information(State) ->

    NodeId = maps:get(id, State),

    KnownNodes = maps:get(known_nodes, State),

    Ref = make_ref(),

    maps:foreach(

        fun(PeerId, PeerPid) ->

            case PeerId =/= NodeId
                andalso is_process_alive(PeerPid) of

                true ->

                    PeerPid ! {
                        repair_state_request,
                        NodeId,
                        self(),
                        Ref
                    };

                false ->
                    ok

            end

        end,
        KnownNodes
    ),

    ok.


%% ============================================================
%% NEIGHBORHOOD SET
%% ============================================================

build_neighborhood_set(SelfId, AllIds, SetSize) ->

    OtherIds = [
        Id
        || Id <- AllIds,
           Id =/= SelfId
    ],

    Sorted = lists:sort(

        fun(A, B) ->

            DistanceA = abs(SelfId - A),
            DistanceB = abs(SelfId - B),

            case DistanceA =:= DistanceB of

                true ->
                    A < B;

                false ->
                    DistanceA < DistanceB

            end

        end,
        lists:usort(OtherIds)
    ),

    lists:sublist(Sorted, SetSize).


%% ============================================================
%% KEEP ONLY LOCALLY REFERENCED PEER PROCESSES
%% ============================================================

trim_known_nodes(
    SelfId,
    CandidateNodes,
    RoutingTable,
    LeafSet,
    NeighborhoodSet
) ->

    RoutingIds = maps:values(RoutingTable),

    LeafIds =
        maps:get(smaller, LeafSet, []) ++
        maps:get(larger, LeafSet, []),

    NeededIds = lists:usort(
        [SelfId] ++
        RoutingIds ++
        LeafIds ++
        NeighborhoodSet
    ),

    maps:with(NeededIds, CandidateNodes).


%% ============================================================
%% CHECK PEER AVAILABILITY
%% ============================================================

is_available_peer(
    undefined,
    _State,
    _Visited
) ->
    false;

is_available_peer(
    PeerId,
    State,
    Visited
) ->

    NodeId = maps:get(id, State),

    KnownNodes = maps:get(known_nodes, State),

    FailedLinks = maps:get(failed_links, State),

    PeerId =/= NodeId
        andalso
    not lists:member(PeerId, Visited)
        andalso
    not lists:member(PeerId, FailedLinks)
        andalso
    case maps:get(PeerId, KnownNodes, undefined) of

        undefined ->
            false;

        PeerPid ->
            is_process_alive(PeerPid)

    end.


%% ============================================================
%% SELECT NEXT HOP USING PASTRY_ROUTING
%% ============================================================

find_available_next_hop(State, Key, Visited) ->

    NodeId = maps:get(id, State),

    RoutingTable = maps:get(routing_table, State),

    LeafSet = maps:get(leaf_set, State),

    NeighborhoodSet = maps:get(neighborhood_set, State),

    %% Use the shared routing implementation.

    Preferred = pastry_routing:next_hop(
        NodeId,
        Key,
        RoutingTable,
        LeafSet,
        NeighborhoodSet
    ),

    case Preferred of

        NodeId ->
            {local, NodeId};

        undefined ->
            {error, no_route};

        _ ->

            case is_available_peer(
                Preferred,
                State,
                Visited
            ) of

                true ->
                    {next, Preferred};

                false ->

                    %% If the preferred entry is unavailable,
                    %% try another locally known candidate.

                    fallback_available_peer(
                        State,
                        Key,
                        Visited
                    )

            end

    end.


%% ============================================================
%% FAILURE-AWARE FALLBACK ROUTING
%% ============================================================

fallback_available_peer(State, Key, Visited) ->

    NodeId = maps:get(id, State),

    RoutingTable = maps:get(routing_table, State),

    LeafSet = maps:get(leaf_set, State),

    NeighborhoodSet = maps:get(neighborhood_set, State),

    RoutingIds = maps:values(RoutingTable),

    LeafIds =
        maps:get(smaller, LeafSet, []) ++
        maps:get(larger, LeafSet, []),

    Candidates = lists:usort(
        RoutingIds ++ LeafIds ++ NeighborhoodSet
    ),

    Row = pastry_routing:common_prefix(NodeId, Key),

    AvailableCandidates = [

        Id

        || Id <- Candidates,

           pastry_routing:common_prefix(Id, Key) >= Row,

           circular_distance(Id, Key) <
              circular_distance(NodeId, Key),

           is_available_peer(Id, State, Visited)

    ],

    case AvailableCandidates of

        [] ->
            {local, NodeId};

        _ ->

            {next, closest_node(Key, AvailableCandidates)}

    end.


%% ============================================================
%% CLOSEST NODE
%% ============================================================

closest_node(_Key, []) ->
    undefined;

closest_node(Key, Candidates) ->
    {_, BestId} = lists:min([
        {circular_distance(Key, Id), Id}
        || Id <- Candidates
    ]),
    BestId.

circular_distance(A, B) ->
    Difference = abs(A - B),
    min(Difference, ?ID_SPACE - Difference).


%% ============================================================
%% NORMAL MESSAGE ROUTING
%% ============================================================

route_message(
    State,
    OriginPid,
    Ref,
    Key,
    Payload,
    Hops,
    Visited
) ->

    NodeId = maps:get(id, State),

    UpdatedVisited = lists:usort(
        [NodeId | Visited]
    ),

    Decision = find_available_next_hop(
        State,
        Key,
        UpdatedVisited
    ),

    KnownNodes = maps:get(known_nodes, State),

    case Decision of

        {local, NodeId} ->

            OriginPid ! {
                route_result,
                Ref,
                {delivered, NodeId, Payload},
                Hops
            };

        {next, NextHop} ->

            case maps:get(NextHop, KnownNodes, undefined) of

                undefined ->

                    OriginPid ! {
                        route_result,
                        Ref,
                        {error, unavailable_route, NextHop},
                        Hops
                    };

                NextPid ->

                    case is_available_peer(
                        NextHop,
                        State,
                        UpdatedVisited
                    ) of

                        true ->

                            NextPid ! {
                                forward,
                                OriginPid,
                                Ref,
                                Key,
                                Payload,
                                Hops + 1,
                                UpdatedVisited
                            };

                        false ->

                            OriginPid ! {
                                route_result,
                                Ref,
                                {error, peer_unavailable, NextHop},
                                Hops
                            }

                    end

            end;

        {error, Reason} ->

            OriginPid ! {
                route_result,
                Ref,
                {error, Reason},
                Hops
            }

    end.


%% ============================================================
%% KEY-VALUE ROUTING
%% ============================================================

route_kv_request(
    State,
    OriginPid,
    Ref,
    Key,
    Operation,
    Hops,
    Visited
) ->

    NodeId = maps:get(id, State),

    UpdatedVisited = lists:usort(
        [NodeId | Visited]
    ),

    Decision = find_available_next_hop(
        State,
        Key,
        UpdatedVisited
    ),

    KnownNodes = maps:get(known_nodes, State),

    case Decision of

        {local, NodeId} ->

            {Result, NewState} = execute_operation(
                State,
                Operation
            ),

            OriginPid ! {
                kv_result,
                Ref,
                {ok, Result, NodeId},
                Hops
            },

            NewState;

        {next, NextHop} ->

            case maps:get(NextHop, KnownNodes, undefined) of

                undefined ->

                    OriginPid ! {
                        kv_result,
                        Ref,
                        {error, unavailable_route, NextHop},
                        Hops
                    },

                    State;

                NextPid ->

                    case is_available_peer(
                        NextHop,
                        State,
                        UpdatedVisited
                    ) of

                        true ->

                            NextPid ! {
                                kv_forward,
                                OriginPid,
                                Ref,
                                Key,
                                Operation,
                                Hops + 1,
                                UpdatedVisited
                            },

                            State;

                        false ->

                            OriginPid ! {
                                kv_result,
                                Ref,
                                {error, peer_unavailable, NextHop},
                                Hops
                            },

                            State

                    end

            end;

        {error, Reason} ->

            OriginPid ! {
                kv_result,
                Ref,
                {error, Reason},
                Hops
            },

            State

    end.


%% ============================================================
%% KEY-VALUE OPERATIONS
%% ============================================================

execute_operation(
    State,
    {put, Key, Value}
)
    when is_integer(Key),
         Key >= 0,
         Key < ?ID_SPACE,
         is_list(Value) ->

    Storage = maps:get(storage, State),

    NewStorage = maps:put(
        Key,
        Value,
        Storage
    ),

    NewState = State#{
        storage => NewStorage
    },

    {
        {stored, Key, Value},
        NewState
    };


execute_operation(
    State,
    {get, Key}
)
    when is_integer(Key),
         Key >= 0,
         Key < ?ID_SPACE ->

    Storage = maps:get(storage, State),

    case maps:get(Key, Storage, undefined) of

        undefined ->
            {{not_found, Key}, State};

        Value ->
            {{value, Key, Value}, State}

    end;


execute_operation(State, _Operation) ->

    {
        {error, invalid_operation},
        State
    }.