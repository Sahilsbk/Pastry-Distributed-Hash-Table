-module(pastry_application).

-export([put/4, get/3]).

-define(ID_SPACE, 65536).

%% ============================================================
%% STORE A STRING USING A PASTRY KEY
%% ============================================================

put(StartPid, Key, Value, Timeout)
    when is_pid(StartPid),
         is_integer(Key),
         Key >= 0,
         Key < ?ID_SPACE,
         is_list(Value),
         is_integer(Timeout),
         Timeout > 0 ->

    request(
        StartPid,
        Key,
        {put, Key, Value},
        Timeout
    );

put(_StartPid, _Key, _Value, _Timeout) ->
    {error, invalid_put_arguments}.

%% ============================================================
%% RETRIEVE A VALUE USING A PASTRY KEY
%% ============================================================

get(StartPid, Key, Timeout)
    when is_pid(StartPid),
         is_integer(Key),
         Key >= 0,
         Key < ?ID_SPACE,
         is_integer(Timeout),
         Timeout > 0 ->

    request(
        StartPid,
        Key,
        {get, Key},
        Timeout
    );

get(_StartPid, _Key, _Timeout) ->
    {error, invalid_get_arguments}.

%% ============================================================
%% SEND APPLICATION REQUEST THROUGH PASTRY
%% ============================================================

request(StartPid, Key, Operation, Timeout) ->

    Ref = make_ref(),

    StartPid ! {
        kv_request,
        self(),
        Ref,
        Key,
        Operation
    },

    receive

        {kv_result, Ref, Result, Hops} ->
            {Result, Hops}

    after Timeout ->

        {error, timeout}

    end.