
-module(pastry_routing).

-export([
    to_base4/1,
    common_prefix/2,
    build_leaf_set/3,
    build_routing_table/2,
    next_hop/4,
    next_hop/5
]).

-define(ID_SPACE, 65536).
-define(ID_WIDTH, 8).

%% ============================================================
%% IDENTIFIER REPRESENTATION
%% ============================================================

to_base4(Number)
    when is_integer(Number),
         Number >= 0,
         Number < ?ID_SPACE ->
    to_base4_digits(Number, ?ID_WIDTH, []).

to_base4_digits(_Number, 0, Acc) ->
    Acc;
to_base4_digits(Number, Width, Acc) ->
    to_base4_digits(
        Number div 4,
        Width - 1,
        [Number rem 4 | Acc]
    ).

common_prefix(Id1, Id2)
    when is_integer(Id1),
         is_integer(Id2),
         Id1 >= 0, Id1 < ?ID_SPACE,
         Id2 >= 0, Id2 < ?ID_SPACE ->
    common_prefix_digits(to_base4(Id1), to_base4(Id2), 0).

common_prefix_digits([A | Rest1], [B | Rest2], Count)
    when A =:= B ->
    common_prefix_digits(Rest1, Rest2, Count + 1);
common_prefix_digits(_, _, Count) ->
    Count.

%% ============================================================
%% CIRCULAR IDENTIFIER DISTANCE
%% ============================================================

circular_distance(A, B) ->
    Difference = abs(A - B),
    min(Difference, ?ID_SPACE - Difference).

clockwise_distance(From, To) ->
    (To - From + ?ID_SPACE) rem ?ID_SPACE.

counterclockwise_distance(From, To) ->
    (From - To + ?ID_SPACE) rem ?ID_SPACE.

%% ============================================================
%% LEAF SET
%% ============================================================

%% smaller = closest predecessors in circular order.
%% larger  = closest successors in circular order.

build_leaf_set(SelfId, CandidateIds, LeafSize)
    when is_integer(SelfId),
         SelfId >= 0,
         SelfId < ?ID_SPACE,
         is_list(CandidateIds),
         is_integer(LeafSize),
         LeafSize >= 0 ->

    ValidIds = [
        Id
        || Id <- valid_ids(CandidateIds),
           Id =/= SelfId
    ],

    Smaller = lists:sort(
        fun(A, B) ->
            counterclockwise_distance(SelfId, A) <
            counterclockwise_distance(SelfId, B)
        end,
        ValidIds
    ),

    Larger = lists:sort(
        fun(A, B) ->
            clockwise_distance(SelfId, A) <
            clockwise_distance(SelfId, B)
        end,
        ValidIds
    ),

    Half = LeafSize div 2,

    ClosestSmaller = lists:sublist(Smaller, Half),

    ClosestLarger = lists:sublist(
        Larger,
        LeafSize - length(ClosestSmaller)
    ),

    #{
        smaller => ClosestSmaller,
        larger => ClosestLarger
    }.

%% ============================================================
%% ROUTING TABLE
%% ============================================================

%% Routing table entry:
%% {{Row, Digit} => PeerId}

build_routing_table(SelfId, CandidateIds)
    when is_integer(SelfId),
         SelfId >= 0,
         SelfId < ?ID_SPACE,
         is_list(CandidateIds) ->

    SelfDigits = to_base4(SelfId),

    ValidIds = [
        Id
        || Id <- valid_ids(CandidateIds),
           Id =/= SelfId
    ],

    Positions = [
        {Row, Digit}
        || Row <- lists:seq(0, ?ID_WIDTH - 1),
           Digit <- lists:seq(0, 3),
           Digit =/= lists:nth(Row + 1, SelfDigits)
    ],

    lists:foldl(
        fun({Row, Digit}, Table) ->
            Candidates = [
                Id
                || Id <- ValidIds,
                   common_prefix(SelfId, Id) =:= Row,
                   lists:nth(Row + 1, to_base4(Id)) =:= Digit
            ],

            case Candidates of
                [] ->
                    Table;
                _ ->
                    maps:put(
                        {Row, Digit},
                        closest_node(SelfId, Candidates),
                        Table
                    )
            end
        end,
        #{},
        Positions
    ).

%% ============================================================
%% NEXT-HOP SELECTION
%% ============================================================

next_hop(SelfId, Key, RoutingTable, LeafSet) ->
    next_hop(SelfId, Key, RoutingTable, LeafSet, []).

next_hop(
    SelfId,
    Key,
    RoutingTable,
    LeafSet,
    NeighborhoodSet
)
    when is_integer(SelfId),
         is_integer(Key),
         SelfId >= 0,
         SelfId < ?ID_SPACE,
         Key >= 0,
         Key < ?ID_SPACE,
         is_map(RoutingTable),
         is_map(LeafSet),
         is_list(NeighborhoodSet) ->

    Smaller = maps:get(smaller, LeafSet, []),
    Larger = maps:get(larger, LeafSet, []),

    LeafIds = [
        Id
        || Id <- valid_ids(Smaller ++ Larger),
           Id =/= SelfId
    ],

    LeafRangeIds = [SelfId | LeafIds],

    %% Check whether the key lies within the circular interval
    %% covered by this peer's predecessor and successor leaf sets.

    case key_in_leaf_range(SelfId, Key, Smaller, Larger) of
        true ->
            closest_node(Key, LeafRangeIds);

        false ->
            Row = common_prefix(SelfId, Key),

            case Row >= ?ID_WIDTH of
                true ->
                    SelfId;

                false ->
                    KeyDigits = to_base4(Key),
                    Digit = lists:nth(Row + 1, KeyDigits),

                    Preferred = maps:get(
                        {Row, Digit},
                        RoutingTable,
                        undefined
                    ),

                    case valid_next_hop(
                        SelfId,
                        Key,
                        Row,
                        Preferred
                    ) of
                        true ->
                            Preferred;

                        false ->
                            RoutingIds = maps:values(RoutingTable),

                            fallback(
                                SelfId,
                                Key,
                                Row,
                                RoutingIds ++ LeafIds ++ NeighborhoodSet
                            )
                    end
            end
    end.

key_in_leaf_range(SelfId, Key, Smaller, Larger) ->
    BackwardReach = case Smaller of
        [] -> 0;
        _ ->
            lists:max([
                counterclockwise_distance(SelfId, Id)
                || Id <- Smaller
            ])
    end,

    ForwardReach = case Larger of
        [] -> 0;
        _ ->
            lists:max([
                clockwise_distance(SelfId, Id)
                || Id <- Larger
            ])
    end,

    BackwardDistance = counterclockwise_distance(SelfId, Key),
    ForwardDistance = clockwise_distance(SelfId, Key),

    ForwardDistance =< ForwardReach
        orelse
    BackwardDistance =< BackwardReach.

%% ============================================================
%% FALLBACK ROUTING
%% ============================================================

fallback(SelfId, Key, Row, CandidateIds) ->
    Candidates = [
        Id
        || Id <- valid_ids(CandidateIds),
           Id =/= SelfId,
           common_prefix(Id, Key) >= Row,
           circular_distance(Id, Key) <
               circular_distance(SelfId, Key)
    ],

    case Candidates of
        [] ->
            SelfId;
        _ ->
            closest_node(Key, Candidates)
    end.

%% ============================================================
%% VALIDATE ROUTING-TABLE NEXT HOP
%% ============================================================

valid_next_hop(SelfId, Key, Row, Candidate)
    when is_integer(Candidate),
         Candidate >= 0,
         Candidate < ?ID_SPACE,
         Candidate =/= SelfId ->

    common_prefix(Candidate, Key) >= Row
        andalso
    circular_distance(Candidate, Key) <
        circular_distance(SelfId, Key);

valid_next_hop(_, _, _, _) ->
    false.

%% ============================================================
%% HELPERS
%% ============================================================

valid_ids(Ids) ->
    lists:usort([
        Id
        || Id <- Ids,
           is_integer(Id),
           Id >= 0,
           Id < ?ID_SPACE
    ]).

closest_node(_Key, []) ->
    undefined;

closest_node(Key, Candidates) ->
    {_, BestId} = lists:min([
        {circular_distance(Key, Id), Id}
        || Id <- Candidates
    ]),
    BestId.
