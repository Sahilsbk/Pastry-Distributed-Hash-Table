-module(pastry_failure).

-export([
    new/0,
    fail_node/2,
    restore_node/2,
    is_node_alive/2,
    fail_connection/3,
    restore_connection/3,
    is_connection_alive/3,
    get_failed_nodes/1,
    get_failed_connections/1,
    remove_node/2,
    remove_connection/3,
    available_peers/2
]).

%% ============================================================
%% INITIALIZE FAILURE STATE
%% ============================================================

new() ->
    #{
        failed_nodes => [],
        failed_connections => []
    }.

%% ============================================================
%% NODE FAILURE
%% ============================================================

fail_node(State, NodeId) ->

    FailedNodes = maps:get(failed_nodes, State, []),

    State#{
        failed_nodes =>
            lists:usort([NodeId | FailedNodes])
    }.

restore_node(State, NodeId) ->

    FailedNodes = maps:get(failed_nodes, State, []),

    State#{
        failed_nodes =>
            lists:delete(NodeId, FailedNodes)
    }.

is_node_alive(State, NodeId) ->

    not lists:member(
        NodeId,
        maps:get(failed_nodes, State, [])
    ).

remove_node(State, NodeId) ->

    FailedNodes = maps:get(failed_nodes, State, []),

    State#{
        failed_nodes =>
            lists:delete(NodeId, FailedNodes)
    }.

%% ============================================================
%% CONNECTION FAILURE
%% ============================================================

fail_connection(State, NodeA, NodeB) ->

    Connection = normalize_connection(NodeA, NodeB),

    FailedConnections = maps:get(
        failed_connections,
        State,
        []
    ),

    State#{
        failed_connections =>
            lists:usort([Connection | FailedConnections])
    }.

restore_connection(State, NodeA, NodeB) ->

    Connection = normalize_connection(NodeA, NodeB),

    FailedConnections = maps:get(
        failed_connections,
        State,
        []
    ),

    State#{
        failed_connections =>
            lists:delete(Connection, FailedConnections)
    }.

remove_connection(State, NodeA, NodeB) ->
    restore_connection(State, NodeA, NodeB).

is_connection_alive(State, NodeA, NodeB) ->

    Connection = normalize_connection(NodeA, NodeB),

    not lists:member(
        Connection,
        maps:get(failed_connections, State, [])
    ).

%% ============================================================
%% CONNECTION NORMALIZATION
%% ============================================================

normalize_connection(NodeA, NodeB)
    when NodeA =< NodeB ->
    {NodeA, NodeB};

normalize_connection(NodeA, NodeB) ->
    {NodeB, NodeA}.

%% ============================================================
%% FAILURE INFORMATION
%% ============================================================

get_failed_nodes(State) ->
    maps:get(failed_nodes, State, []).

get_failed_connections(State) ->
    maps:get(failed_connections, State, []).

%% ============================================================
%% AVAILABLE PEERS
%% ============================================================

available_peers(State, CandidateIds) ->

    FailedNodes = get_failed_nodes(State),
    FailedConnections = get_failed_connections(State),

    [
        Id
        || Id <- CandidateIds,
           not lists:member(Id, FailedNodes),
           not lists:member(
               {min(Id, 0), max(Id, 0)},
               FailedConnections
           )
    ].