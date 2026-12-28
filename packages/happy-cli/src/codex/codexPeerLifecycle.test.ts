/** Protocol fixtures exercise the real dispatcher and its outgoing JSON-RPC stream. */
import { PassThrough } from 'node:stream';
import { describe, expect, it } from 'vitest';
import { CodexAppServerClient } from './codexAppServerClient';
import { CodexPermissionHandler } from './utils/permissionHandler';
import { QuestionForms, QuestionWithdrawnError, checkQuestionTurn, withdrawQuestionReply } from './questionForms';
import { nativeQuestionAnswers, nativeQuestionForm } from './userQuestions';
import type { ApiSessionClient } from '@/api/apiSession';
import type { AgentState } from '@/api/types';

function harness() {
    const client = new CodexAppServerClient();
    const input = new PassThrough();
    const output: string[] = [];
    input.on('data', data => output.push(data.toString()));
    const dispatcher = client as unknown as {
        process: { stdin: PassThrough };
        _threadId: string;
        _turnId: string;
        pendingInterrupt: Promise<void> | null;
        handleLine(line: string): void;
        pendingTurnCompletion: { turnId: string; resolve(aborted: boolean): void } | null;
        handleServerRequest(id: number, method: string, params: unknown): Promise<void>;
        handleNotification(method: string, params: unknown): void;
        cancelServerRequests(): void;
    };
    dispatcher.process = { stdin: input };
    dispatcher._threadId = 'thread';
    return { client, dispatcher, output };
}

describe('Codex peer lifecycle', () => {
    function questionHarness() {
        const h = harness();
        const forms = new QuestionForms();
        h.client.setQuestionHandler(async (request, signal) => {
            const id = `question-${request.requestId}`;
            const questions = nativeQuestionForm(request.questions);
            const cancel = () => forms.cancel(id);
            const waiting = forms.ask(id, questions);
            signal.addEventListener('abort', cancel, { once: true });
            if (signal.aborted) cancel();
            try {
                const answers = await waiting;
                return answers ? nativeQuestionAnswers(questions, answers) : { answers: {} };
            } finally {
                signal.removeEventListener('abort', cancel);
            }
        });
        const params = { threadId: 'thread', turnId: 'turn', itemId: 'item', questions: [
            { id: 'q', header: '', question: 'Choose', options: [{ label: 'A' }, { label: 'B' }] },
        ] };
        const reply = { id: 'question-7', kind: 'form', status: 'answered', answers: { q: { options: ['B'] } } };
        return { ...h, forms, params, reply };
    }

    it('writes a normal answer to the original native request and forwards the subsequent turn completion', async () => {
        const h = questionHarness();
        const events: unknown[] = [];
        h.client.setEventHandler(event => events.push(event));
        const waiting = h.dispatcher.handleServerRequest(7, 'item/tool/requestUserInput', h.params);
        await expect(h.forms.reply(h.reply)).resolves.toEqual({ ok: true });
        await waiting;
        expect(h.output.map(line => JSON.parse(line))).toEqual([{ jsonrpc: '2.0', id: 7, result: { answers: { q: { answers: ['B'] } } } }]);
        h.dispatcher.handleNotification('turn/completed', { threadId: 'thread', turn: { id: 'turn', status: 'completed' } });
        expect(events).toContainEqual(expect.objectContaining({ type: 'task_complete', turn_id: 'turn' }));
    });

    it.each(['peer', 'disconnect'] as const)('does not report or send an answer when %s closes its native request during submission', async close => {
        const h = questionHarness();
        const waiting = h.dispatcher.handleServerRequest(7, 'item/tool/requestUserInput', h.params);
        const other = h.dispatcher.handleServerRequest(8, 'item/tool/requestUserInput', h.params);
        const submission = h.forms.reply(h.reply);
        if (close === 'peer') {
            h.dispatcher.handleNotification('serverRequest/resolved', { threadId: 'other', requestId: 7 });
            expect(h.forms.snapshot().communications['question-7']).toBeDefined();
            h.dispatcher.handleNotification('serverRequest/resolved', { threadId: 'thread', requestId: 7 });
            expect(h.forms.snapshot().communications['question-8']).toBeDefined();
        } else {
            h.dispatcher.cancelServerRequests();
        }
        await expect(submission).rejects.toThrow('Question closed before submission was confirmed');
        await waiting;
        expect(h.forms.snapshot().completedCommunications['question-7']).toMatchObject({ status: 'cancelled' });
        expect(h.forms.snapshot().completedCommunications['question-7'].answers).toBeUndefined();
        expect(h.output).toEqual([]);
        h.dispatcher.cancelServerRequests();
        await other;
        expect(h.output).toEqual([]);
    });

    it.each(['start', 'steer', 'changed turn'])('checks %s at the real input gate after cancellation or a turn change', async path => {
        const { client, dispatcher, output } = harness();
        let release!: () => void;
        client.nativeInputGate = async send => {
            await new Promise<void>(resolve => { release = resolve; });
            return send();
        };
        const forms = new QuestionForms();
        forms.open('answer', [], async () => {});
        const selected = { threadId: 'thread' };
        const queued = new Map([['answer', selected]]);
        if (path !== 'start') dispatcher._turnId = 'active';
        const sending = path === 'start' ? client.sendTurnAndWait('answer', {
            beforeSend: () => checkQuestionTurn(queued, 'answer', selected, client.threadId),
        }) : client.steerTurn('answer', forms.beforeSteer('answer'));
        expect(output).toEqual([]);
        if (path === 'changed turn') dispatcher._turnId = 'new';
        else {
            forms.cancel('answer');
            queued.delete('answer');
        }
        release();
        await expect(sending).rejects.toThrow(path === 'changed turn' ? 'Codex turn changed' : QuestionWithdrawnError);
        expect(output).toEqual([]);
    });

    it('does not call an in-flight dispatch a known rejection', () => {
        const errors: Error[] = [];
        for (const attempted of [false, true]) {
            withdrawQuestionReply({ threadId: 't', formId: 'f', attempted, resolve: () => {}, reject: e => errors.push(e) });
        }
        expect(errors[0]).toBeInstanceOf(QuestionWithdrawnError);
        expect(errors[1]).not.toBeInstanceOf(QuestionWithdrawnError);
    });

    it('does not consume input while an earlier interrupt is pending or after shutdown before dispatch', async () => {
        const { client, dispatcher, output } = harness();
        let release!: () => void;
        dispatcher.pendingInterrupt = new Promise<void>(resolve => { release = resolve; });
        let consumed = false;
        let stopping = false;
        const sending = client.sendTurnAndWait('queued', { beforeSend: () => {
            if (stopping) throw new Error('stopped before submission');
            consumed = true;
        } });
        expect(consumed).toBe(false);
        expect(output).toEqual([]);
        stopping = true;
        release();
        await expect(sending).rejects.toThrow('stopped before submission');
        expect(consumed).toBe(false);
        expect(output).toEqual([]);
    });

    it('records attempted input immediately before sending and retains its receipt if the request fails', async () => {
        const { client, dispatcher, output } = harness();
        let consumed = false;
        const sending = client.sendTurnAndWait('queued', { beforeSend: () => {
            expect(output).toEqual([]);
            consumed = true;
        } });
        expect(consumed).toBe(true);
        const request = JSON.parse(output[0]) as { id: number; method: string };
        expect(request.method).toBe('turn/start');
        dispatcher.handleLine(JSON.stringify({ id: request.id, error: { code: -32000, message: 'connection outcome unknown' } }));
        await expect(sending).rejects.toThrow();
        expect(consumed).toBe(true);
    });

    it('forwards completed native user messages with identity and attachments', () => {
        const { client, dispatcher } = harness();
        const events: unknown[] = [];
        client.setEventHandler(event => events.push(event));
        const item = { type: 'userMessage', id: 'user-1', clientId: 'terminal-1', content: [
            { type: 'text', text: 'inspect this' }, { type: 'localImage', path: '/project/image.png' },
        ] };
        dispatcher.handleNotification('item/started', { threadId: 'thread', turnId: 'turn', item });
        expect(events).toEqual([]);
        dispatcher.handleNotification('item/completed', { threadId: 'thread', turnId: 'turn', item });
        expect(events).toEqual([{ type: 'native_user_message', threadId: 'thread', turnId: 'turn', item }]);
    });

    it('withdraws only the resolved approval from the actual permission state consumer', async () => {
        const { client, dispatcher, output } = harness();
        let state: AgentState = {};
        const session = {
            rpcHandlerManager: { registerHandler() {} },
            updateAgentState(update: (value: AgentState) => AgentState) { state = update(state); },
        } as unknown as ApiSessionClient;
        const permissions = new CodexPermissionHandler(session, false);
        client.setApprovalHandler(async (params, signal) => {
            return (await permissions.handleToolCall(params.callId, 'CodexBash', { command: params.command }, signal)).decision;
        });
        const one = dispatcher.handleServerRequest(17, 'item/commandExecution/requestApproval', { threadId: 'thread', itemId: 'one', command: ['pwd'] });
        const two = dispatcher.handleServerRequest(18, 'item/commandExecution/requestApproval', { threadId: 'thread', itemId: 'two', command: ['ls'] });
        expect(Object.keys(state.requests ?? {})).toHaveLength(2);
        dispatcher.handleNotification('serverRequest/resolved', { threadId: 'thread', requestId: 17 });
        await one;
        expect(Object.values(state.requests ?? {}).map(r => r.toolUseId)).toEqual(['thread:two']);
        expect(Object.values(state.completedRequests ?? {})).toMatchObject([{ toolUseId: 'thread:one', status: 'canceled' }]);
        expect(output).toEqual([]);
        permissions.abortAll();
        await two;
        expect(output.map(line => JSON.parse(line))).toEqual([{ jsonrpc: '2.0', id: 18, result: { decision: 'cancel' } }]);
    });

    it.each(['interrupted', 'completed'])('waits for authoritative %s after idle', status => {
        const { client, dispatcher } = harness();
        const results: boolean[] = [];
        const events: unknown[] = [];
        client.setEventHandler(event => events.push(event));
        dispatcher._turnId = 'turn';
        dispatcher.pendingTurnCompletion = { turnId: 'turn', resolve: aborted => results.push(aborted) };
        dispatcher.handleNotification('thread/status/changed', { threadId: 'thread', status: { type: 'idle' } });
        expect(results).toEqual([]);
        expect(events).toEqual([]);
        dispatcher.handleNotification('turn/completed', { threadId: 'thread', turn: { id: 'turn', status } });
        expect(results).toEqual([status === 'interrupted']);
        expect(events).toEqual([expect.objectContaining({ type: status === 'interrupted' ? 'turn_aborted' : 'task_complete', status })]);
    });

    it.each([
        ['item/commandExecution/requestApproval', {}],
        ['item/fileChange/requestApproval', {}],
        ['mcpServer/elicitation/request', { serverName: 'tool', mode: 'form', requestedSchema: { type: 'object', properties: {} }, _meta: { codex_approval_kind: 'mcp_tool_call' } }],
    ])('withdraws peer-resolved %s and suppresses a late reply', async (method, extra) => {
        const { client, dispatcher, output } = harness();
        let signal: AbortSignal | undefined;
        let finish!: (decision: 'approved') => void;
        client.setApprovalHandler(async (_params, incomingSignal?: AbortSignal) => {
            signal = incomingSignal;
            return new Promise(resolve => { finish = resolve; });
        });
        const waiting = dispatcher.handleServerRequest(17, method, { threadId: 'thread', itemId: 'item', ...extra });
        dispatcher.handleNotification('serverRequest/resolved', { threadId: 'unrelated', requestId: 17 });
        const before = signal?.aborted;
        dispatcher.handleNotification('serverRequest/resolved', { threadId: 'thread', requestId: 17 });
        const after = signal?.aborted;
        finish('approved');
        await waiting;
        expect(before).toBe(false);
        expect(after).toBe(true);
        expect(output).toEqual([]);
    });
});
