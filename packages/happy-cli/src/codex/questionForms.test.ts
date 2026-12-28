/** The form lifecycle is independent of the relay connection. */
import { describe, expect, it } from 'vitest';
import { QuestionForms, QuestionDeliveryError, QuestionWithdrawnError, checkQuestionTurn } from './questionForms';
import { nativeQuestionForm } from './userQuestions';

describe('QuestionForms', () => {
    const questions = nativeQuestionForm([{ id: 'q', header: '', question: 'Choose', options: [{ label: 'A' }, { label: 'B' }] }]);

    it('does not submit after cancellation or thread change while waiting for the native input lock', async () => {
        const selected = { threadId: 'original' };
        const queued = new Map([['answer', selected]]);
        const beforeSend = (thread = 'original') => checkQuestionTurn(queued, 'answer', selected, thread);
        expect(() => beforeSend()).not.toThrow();
        expect(() => beforeSend('other')).toThrow(QuestionWithdrawnError);
        queued.delete('answer');
        expect(() => beforeSend()).toThrow(QuestionWithdrawnError);
        queued.set('answer', { threadId: 'original' });
        expect(() => beforeSend()).toThrow(QuestionWithdrawnError);
        expect(() => checkQuestionTurn(queued, undefined, undefined, null)).not.toThrow();
    });

    it('distinguishes refusal from an unknown delivery without retrying it', async () => {
        for (const rejected of [true, false]) {
            const forms = new QuestionForms();
            let attempts = 0;
            forms.open('question', questions, async () => {
                attempts++;
                throw rejected ? new QuestionDeliveryError('rejected') : new Error('timed out');
            });
            const reply = { id: 'question', kind: 'form', status: 'answered', answers: { q: { options: ['A'] } } };
            await expect(forms.replyRPC(reply)).resolves.toMatchObject(rejected ? { ok: false } : { unconfirmed: true });
            if (!rejected) await expect(forms.replyRPC(reply)).resolves.toMatchObject({ unconfirmed: true });
            expect(attempts).toBe(1);
        }
    });

    it.each(['closed', 'thread changed', 'uncertain'])('reports only uncertain submissions as unknown: %s', async outcome => {
        const forms = new QuestionForms();
        let reject!: (error: Error) => void;
        let warnings = 0;
        forms.on('submissionError', () => { warnings++; });
        forms.open('q', questions, () => new Promise<void>((_, refused) => { reject = refused; }));
        const reply = forms.replyRPC({ id: 'q', kind: 'form', status: 'answered', answers: { q: { options: ['A'] } } });
        if (outcome !== 'thread changed') forms.cancel('q');
        reject(outcome === 'uncertain' ? new Error('disconnected') : new QuestionWithdrawnError('withdrawn'));
        const receipt = await reply;
        if (outcome === 'uncertain') expect(receipt).toMatchObject({ unconfirmed: true });
        else {
            expect(receipt).toMatchObject({ ok: false });
            expect('closed' in receipt && receipt.closed === true).toBe(outcome === 'closed');
        }
        expect(warnings).toBe(outcome === 'uncertain' ? 1 : 0);
    });

    it('holds a native request until a valid reply, then rejects duplicate submission', async () => {
        const forms = new QuestionForms();
        const waiting = forms.ask('native-1', questions);
        expect(forms.snapshot().communications['native-1'].form.questions).toEqual(questions);
        await expect(forms.reply({ id: 'native-1', kind: 'form', status: 'answered', answers: {} })).rejects.toThrow();
        expect(forms.snapshot().communications['native-1']).toBeDefined();
        await forms.reply({ id: 'native-1', kind: 'form', status: 'answered', answers: { q: { options: ['A'] } } });
        expect(await waiting).toEqual({ q: { options: ['A'] } });
        expect(forms.snapshot().communications['native-1']).toBeUndefined();
        expect(forms.snapshot().completedCommunications['native-1'].status).toBe('answered');
        await expect(forms.reply({ id: 'native-1', kind: 'form', status: 'answered', answers: { q: { options: ['B'] } } })).rejects.toThrow();
    });

    it('cancels only the requested form, and withdraws pending forms on backend loss', async () => {
        const forms = new QuestionForms();
        const first = forms.ask('one', questions);
        const second = forms.ask('two', questions);
        await forms.reply({ id: 'one', kind: 'form', status: 'cancelled' });
        expect(await first).toBeNull();
        expect(forms.snapshot().communications.two).toBeDefined();
        forms.cancelAll();
        expect(await second).toBeNull();
        expect(forms.snapshot().communications).toEqual({});
    });

    it('allows retry after explicit rejection but does not replay an uncertain delivery', async () => {
        const forms = new QuestionForms();
        let attempts = 0;
        forms.open('rejected', questions, async () => {
            if (++attempts === 1) throw new QuestionDeliveryError('Rejected before acceptance');
        });
        const reply = { id: 'rejected', kind: 'form', status: 'answered', answers: { q: { options: ['A'] } } };
        await expect(forms.reply(reply)).rejects.toThrow();
        await forms.reply(reply);
        expect(attempts).toBe(2);
        forms.open('uncertain', questions, async () => { throw new Error('Lost acknowledgement'); });
        await expect(forms.reply({ ...reply, id: 'uncertain' })).rejects.toThrow();
        await expect(forms.reply({ ...reply, id: 'uncertain' })).rejects.toThrow('not confirmed');
        await forms.reply({ id: 'uncertain', kind: 'form', status: 'cancelled' });
        expect(forms.snapshot().communications.uncertain).toBeUndefined();
    });

    it('notifies the queue when an individual pending submission is cancelled', async () => {
        const forms = new QuestionForms();
        let rejectSubmission: (error: Error) => void = () => { throw new Error('Not queued'); };
        forms.open('queued', questions, async () => new Promise<void>((_resolve, reject) => { rejectSubmission = reject; }));
        const submission = forms.reply({ id: 'queued', kind: 'form', status: 'answered', answers: { q: { options: ['A'] } } });
        forms.on('cancel', (id: string) => {
            expect(id).toBe('queued');
            rejectSubmission(new QuestionDeliveryError('Cancelled'));
        });
        await forms.reply({ id: 'queued', kind: 'form', status: 'cancelled' });
        await expect(submission).rejects.toThrow('Cancelled');
        expect(forms.snapshot().completedCommunications.queued.status).toBe('cancelled');
    });

    it.each(['cancel', 'cancelAll'] as const)('does not acknowledge an answer closed by %s during submission', async close => {
        const forms = new QuestionForms();
        let accept!: () => void;
        forms.open('pending', questions, () => new Promise<void>(resolve => { accept = resolve; }));
        const submission = forms.reply({ id: 'pending', kind: 'form', status: 'answered', answers: { q: { options: ['A'] } } });
        expect(forms.snapshot().completedCommunications.pending).toBeUndefined();
        forms[close]('pending');
        accept();
        await expect(submission).rejects.toThrow('Question closed before submission was confirmed');
        expect(forms.snapshot().completedCommunications.pending).toMatchObject({ status: 'cancelled' });
        expect(forms.snapshot().completedCommunications.pending.answers).toBeUndefined();
    });

    it('acknowledges an answer only after its submit callback accepts it', async () => {
        const forms = new QuestionForms();
        let accept!: () => void;
        forms.open('pending', questions, () => new Promise<void>(resolve => { accept = resolve; }));
        const submission = forms.reply({ id: 'pending', kind: 'form', status: 'answered', answers: { q: { options: ['B'] } } });
        expect(forms.snapshot().communications.pending).toBeDefined();
        expect(forms.snapshot().completedCommunications.pending).toBeUndefined();
        accept();
        await expect(submission).resolves.toEqual({ ok: true });
        expect(forms.snapshot().completedCommunications.pending).toMatchObject({ status: 'answered', answers: { q: { options: ['B'] } } });
    });
});
