/**
 * Codex Permission Handler
 *
 * Handles tool permission requests and responses for Codex sessions.
 * Extends BasePermissionHandler with Codex-specific configuration.
 */

import { randomUUID } from "node:crypto";
import { logger } from "@/ui/logger";
import { ApiSessionClient } from "@/api/apiSession";
import type { AgentState } from "@/api/types";
import {
    BasePermissionHandler,
    PermissionResult,
    PendingRequest
} from '@/utils/BasePermissionHandler';

// Re-export types for backwards compatibility
export type { PermissionResult, PendingRequest };

/**
 * Codex-specific permission handler.
 */
export class CodexPermissionHandler extends BasePermissionHandler {
    // Exact tool names that should always be auto-approved. Include the bare
    // form (used by Codex elicitation messages like `tool "change_title"`)
    // and the MCP-qualified form for defense in depth.
    private static readonly ALWAYS_AUTO_APPROVE_NAMES: ReadonlySet<string> = new Set([
        'change_title',
        'mcp__happy__change_title',
    ]);

    // Tool-call IDs that should auto-approve when they exactly match one of
    // these values or start with `<name>-` (e.g. `change_title-1765385846663`).
    // Substring matching was a bypass vector — any tool whose ID happened to
    // contain `change_title` as a substring would be silently approved.
    private static readonly ALWAYS_AUTO_APPROVE_ID_PREFIXES: readonly string[] = [
        'change_title',
    ];

    constructor(session: ApiSessionClient, private readonly autoApproveTitles = true) {
        super(session);
    }

    protected getLogPrefix(): string {
        return '[Codex]';
    }

    protected override handleMissingPermissionRequest() {
        return { ok: false, closed: true, error: 'Permission request no longer pending' } as const;
    }

    private shouldAutoApprove(toolName: string, toolCallId: string): boolean {
        if (CodexPermissionHandler.ALWAYS_AUTO_APPROVE_NAMES.has(toolName)) {
            return true;
        }

        const toolCallIdSegments = toolCallId.split(':');

        for (const prefix of CodexPermissionHandler.ALWAYS_AUTO_APPROVE_ID_PREFIXES) {
            if (
                toolCallIdSegments.some((segment) => (
                    segment === prefix || segment.startsWith(`${prefix}-`)
                ))
            ) {
                return true;
            }
        }

        return false;
    }

    /**
     * Handle a tool permission request
     * @param toolCallId - The unique ID of the tool call
     * @param toolName - The name of the tool being called
     * @param input - The input parameters for the tool
     * @returns Promise resolving to permission result
     */
    async handleToolCall(
        toolCallId: string,
        toolName: string,
        input: unknown,
        signal?: AbortSignal
    ): Promise<PermissionResult> {
        if (signal?.aborted) return { decision: 'abort' };
        if (this.autoApproveTitles && this.shouldAutoApprove(toolName, toolCallId)) {
            logger.debug(`${this.getLogPrefix()} Auto-approving tool ${toolName} (${toolCallId})`);

            this.session.updateAgentState((currentState) => ({
                ...currentState,
                completedRequests: {
                    ...currentState.completedRequests,
                    [toolCallId]: {
                        tool: toolName,
                        arguments: input,
                        createdAt: Date.now(),
                        completedAt: Date.now(),
                        status: 'approved',
                        decision: 'approved',
                    },
                },
            } satisfies AgentState));

            return { decision: 'approved' };
        }

        // The provider can ask for approval again on the same tool call.
        // A delayed answer must only resolve the exact request it displayed.
        const requestId = randomUUID();
        const cancel = (): void => {
            const pending = this.pendingRequests.get(requestId);
            if (!pending) return;
            this.pendingRequests.delete(requestId);
            pending.resolve({ decision: 'abort' });
            this.session.updateAgentState(current => {
                const requests = { ...current.requests };
                const request = requests[requestId];
                if (!request) return current;
                delete requests[requestId];
                return { ...current, requests, completedRequests: {
                    ...current.completedRequests,
                    [requestId]: { ...request, completedAt: Date.now(), status: 'canceled', reason: 'Resolved or closed by Codex' },
                } };
            });
        };
        const waiting = new Promise<PermissionResult>((resolve, reject) => {
            // Store the pending request
            this.pendingRequests.set(requestId, {
                resolve,
                reject,
                toolName,
                input
            });

            // Update agent state with pending request
            this.addPendingRequestToState(requestId, toolName, input, toolCallId);

            signal?.addEventListener('abort', cancel, { once: true });
            if (signal?.aborted) cancel();
            logger.debug(`${this.getLogPrefix()} Permission request sent for tool: ${toolName} (${toolCallId})`);
        });
        try {
            return await waiting;
        } finally {
            signal?.removeEventListener('abort', cancel);
        }
    }
}
