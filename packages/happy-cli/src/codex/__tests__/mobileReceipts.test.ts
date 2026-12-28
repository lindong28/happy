import { describe, expect, it, vi } from 'vitest';
import { RpcHandlerManager } from '@/api/rpc/RpcHandlerManager';
import { decodeBase64, decrypt, decryptBlob, encodeBase64, encrypt } from '@/api/encryption';
import type { ApiSessionClient } from '@/api/apiSession';
import type { AgentState } from '@/api/types';
import { BasePermissionHandler, type PermissionResult, type PermissionResponse } from '@/utils/BasePermissionHandler';
import { GeminiPermissionHandler } from '@/gemini/utils/permissionHandler';
import { CodexPermissionHandler } from '../utils/permissionHandler';
import { QuestionForms } from '../questionForms';
import { nativeQuestionForm } from '../userQuestions';

vi.mock('@/ui/logger', () => ({ logger: { debug: vi.fn() } }));

class DefaultPermissions extends BasePermissionHandler {
    protected getLogPrefix(): string { return '[Default]'; }
    handleToolCall(id: string, toolName: string, input: unknown): Promise<PermissionResult> {
        return new Promise((resolve, reject) => {
            this.pendingRequests.set(id, { resolve, reject, toolName, input });
            this.addPendingRequestToState(id, toolName, input);
        });
    }
}

function harness(variant: 'legacy' | 'dataKey' = 'dataKey') {
    const key = new Uint8Array(32).fill(7);
    const rpc = new RpcHandlerManager({ scopePrefix: 'session', encryptionKey: key, encryptionVariant: variant });
    const register = vi.spyOn(rpc, 'registerHandler');
    let state: AgentState = {};
    const session = { rpcHandlerManager: rpc, updateAgentState(update: (current: AgentState) => AgentState) { state = update(state); } } as unknown as ApiSessionClient;
    return {
        session, rpc, state: () => state,
        permission: (response: PermissionResponse) => register.mock.calls.find(([name]) => name === 'permission')![1](response),
        async call(method: string, value: unknown) {
            const encoded = await rpc.handleRequest({ method: `session:${method}`, params: encodeBase64(encrypt(key, variant, value)) });
            const bytes = decodeBase64(encoded);
            // Preserve the existing void-success wire payload, including legacy empty plaintext.
            if (variant === 'legacy' && decryptBlob(bytes, key)?.length === 0) return undefined;
            return decrypt(key, variant, bytes);
        },
    };
}

describe('mobile decision receipts', () => {
    it.each([['Base', DefaultPermissions], ['Gemini', GeminiPermissionHandler]] as const)('keeps %s default void receipts for normal and stale decisions', async (_name, Handler) => {
        const h = harness();
        const permissions = new Handler(h.session);
        for (const approved of [true, false]) {
            const id = `request-${approved}`;
            const waiting = permissions.handleToolCall(id, 'Bash', { command: 'pwd' });
            await expect(h.permission({ id, approved, decision: approved ? 'approved' : 'denied' })).resolves.toBeUndefined();
            await expect(waiting).resolves.toEqual({ decision: approved ? 'approved' : 'denied' });
            await expect(h.permission({ id, approved })).resolves.toBeUndefined();
        }
        await expect(h.permission({ id: 'missing', approved: true })).resolves.toBeUndefined();
        const closed = permissions.handleToolCall('closed', 'Bash', {});
        permissions.abortAll();
        await expect(closed).resolves.toEqual({ decision: 'abort' });
        await expect(h.permission({ id: 'closed', approved: true })).resolves.toBeUndefined();
        expect(h.state().completedRequests?.closed).toMatchObject({ status: 'canceled' });
    });

    it.each(['legacy', 'dataKey'] as const)('keeps normal Codex %s success and returns an encrypted error for closed approvals', async variant => {
        const h = harness(variant);
        const permissions = new CodexPermissionHandler(h.session, false);
        for (const decision of ['approved', 'approved_for_session', 'denied', 'abort'] as const) {
            const approved = decision.startsWith('approved');
            const waiting = permissions.handleToolCall(decision, 'CodexBash', { command: 'pwd' });
            const id = Object.keys(h.state().requests!)[0];
            expect(h.state().requests?.[id]).toMatchObject({ toolUseId: decision });
            const reply = { id, approved, decision };
            await expect(h.call('permission', reply)).resolves.toBe(variant === 'legacy' ? undefined : null);
            await expect(waiting).resolves.toEqual({ decision });
            expect(h.state().completedRequests?.[id]).toMatchObject({ status: approved ? 'approved' : 'denied', decision });
            const completed = h.state();
            await expect(h.call('permission', reply)).resolves.toMatchObject({ ok: false, closed: true });
            expect(h.state()).toBe(completed);
        }
        const controller = new AbortController();
        const cancelled = permissions.handleToolCall('closed', 'CodexBash', {}, controller.signal);
        const id = Object.keys(h.state().requests!)[0];
        controller.abort();
        await expect(cancelled).resolves.toEqual({ decision: 'abort' });
        await expect(h.call('permission', { id, approved: true })).resolves.toMatchObject({ ok: false, closed: true });
        expect(h.state().completedRequests?.[id]).toMatchObject({ status: 'canceled', toolUseId: 'closed' });
        await expect(h.call('permission', { id: 'unknown', approved: false })).resolves.toMatchObject({ ok: false, closed: true });
    });

    it.each([true, false])('cannot apply a late approval to the next prompt for the same tool, restart=%s', async restart => {
        const h = harness();
        const handler = new CodexPermissionHandler(h.session, false);
        const call = 'thread:item';
        const first = handler.handleToolCall(call, 'CodexBash', { command: 'pwd' });
        const old = Object.keys(h.state().requests!)[0];
        await h.call('permission', { id: old, approved: true });
        await expect(first).resolves.toEqual({ decision: 'approved' });
        const active = restart ? new CodexPermissionHandler(h.session, false) : handler;
        const second = active.handleToolCall(call, 'CodexBash', { command: 'ls' });
        const current = Object.keys(h.state().requests!)[0];
        expect(current).not.toBe(old);
        expect(h.state().completedRequests?.[old]).toBeUndefined();
        for (const id of [old, call]) {
            await expect(h.call('permission', { id, approved: true, decision: 'approved_for_session' }))
                .resolves.toMatchObject({ ok: false, closed: true });
            expect(h.state().requests?.[current]).toMatchObject({ arguments: { command: 'ls' }, toolUseId: call });
        }
        await h.call('permission', { id: current, approved: false, decision: 'denied' });
        await expect(second).resolves.toEqual({ decision: 'denied' });
    });

    it.each(['legacy', 'dataKey'] as const)('encodes question acceptance and stale errors through the real %s RPC manager', async variant => {
        const h = harness(variant);
        const forms = new QuestionForms();
        h.rpc.registerHandler('communication', value => forms.replyRPC(value));
        const waiting = forms.ask('question', nativeQuestionForm([{ id: 'q', header: '', question: 'Choose', options: [{ label: 'A' }] }]));
        const reply = { id: 'question', kind: 'form', status: 'answered', answers: { q: { options: ['A'] } } };
        await expect(h.call('communication', reply)).resolves.toEqual({ ok: true });
        await expect(waiting).resolves.toEqual(reply.answers);
        await expect(h.call('communication', reply)).resolves.toMatchObject({ closed: true, ok: false });
        expect(forms.snapshot().completedCommunications.question.answers).toEqual(reply.answers);

        let accept!: () => void;
        forms.open('closing', nativeQuestionForm([{ id: 'q', header: '', question: 'Choose', options: [{ label: 'A' }] }]),
            () => new Promise<void>(resolve => { accept = resolve; }));
        const submitting = h.call('communication', { ...reply, id: 'closing' });
        forms.cancel('closing');
        accept();
        await expect(submitting).resolves.toMatchObject({ unconfirmed: true });
        expect(forms.snapshot().completedCommunications.closing).toMatchObject({ status: 'cancelled' });
        expect(forms.snapshot().completedCommunications.closing.answers).toBeUndefined();
    });
});
