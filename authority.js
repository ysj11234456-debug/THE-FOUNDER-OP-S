/**
 * auth/authority.js
 * Central Authentication & Authorization (Authority) Module for FounderOps Atelier.
 *
 * ASSUMPTIONS (marked clearly for easy replacement):
 * 1. Stack: Zero-dependency browser app served by a static HTTP server.
 *    - In production, replace `UserStore` and `SessionStore` with calls to your
 *      backend REST/GraphQL API (e.g., `/api/auth/signup`, `/api/auth/signin`)
 *      backed by PostgreSQL/MongoDB and HttpOnly Secure cookies.
 * 2. Password Hashing: Uses Web Crypto API (SHA-256 + per-user random 16-byte salt).
 *    - Plain-text passwords are NEVER stored, returned, or logged.
 *    - In production backend, replace with `bcrypt` or `argon2id`.
 * 3. Roles:
 *    - 'founder'  : Full access to all pages and mutating actions.
 *    - 'operator' : Access to all pages; cannot reset entire workspace.
 *    - 'viewer'   : Read-only access to dashboards and reports; cannot edit/delete.
 */
(function (global) {
    'use strict';

    const USERS_KEY = 'bo_auth_users_v1';
    const SESSION_KEY = 'bo_auth_session_v1';
    const RESET_TOKENS_KEY = 'bo_auth_reset_tokens_v1';
    const RESET_RATE_KEY = 'bo_auth_reset_rate_v1';
    const SESSION_TTL_MS = 24 * 60 * 60 * 1000; // 24 hours
    const RESET_TOKEN_TTL_MS = 15 * 60 * 1000; // 15 minutes
    const RESET_RATE_WINDOW_MS = 15 * 60 * 1000;
    const RESET_RATE_MAX_REQUESTS = 3;

    const PUBLIC_PAGES = ['auth'];
    const PROTECTED_PAGES = [
        'overview', 'clients', 'notifications', 'sessions',
        'prospects', 'incoming', 'leads', 'dashboard',
        'observations', 'difference', 'beforeafter', 'ai'
    ];

    const ROLE_PERMISSIONS = {
        founder: [
            'view_protected', 'add_prospect', 'edit_prospect', 'delete_prospect',
            'promote_prospect', 'add_lead', 'edit_lead', 'delete_lead',
            'edit_metrics', 'toggle_task', 'add_task', 'delete_task',
            'use_ai', 'reset_workspace', 'edit_profile'
        ],
        operator: [
            'view_protected', 'add_prospect', 'edit_prospect',
            'promote_prospect', 'add_lead', 'edit_lead',
            'edit_metrics', 'toggle_task', 'add_task', 'use_ai'
        ],
        viewer: [
            'view_protected', 'use_ai'
        ]
    };

    // ===== STORAGE ADAPTERS (Replace with backend API calls in production) =====
    function readStore(key, fallback) {
        try {
            const raw = global.localStorage.getItem(key);
            return raw ? JSON.parse(raw) : fallback;
        } catch {
            return fallback;
        }
    }

    function writeStore(key, value) {
        try {
            global.localStorage.setItem(key, JSON.stringify(value));
        } catch {
            // Storage quota exceeded or unavailable
        }
    }

    function removeStore(key) {
        try {
            global.localStorage.removeItem(key);
        } catch {}
    }

    // ===== CRYPTO HELPERS (No plain-text password storage) =====
    function generateRandomHex(byteLength) {
        const bytes = new Uint8Array(byteLength);
        if (global.crypto && global.crypto.getRandomValues) {
            global.crypto.getRandomValues(bytes);
        } else {
            for (let i = 0; i < byteLength; i++) bytes[i] = Math.floor(Math.random() * 256);
        }
        return Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
    }

    async function hashPassword(password, salt) {
        const input = `${salt}:${password}`;
        if (global.crypto && global.crypto.subtle) {
            const encoded = new TextEncoder().encode(input);
            const digest = await global.crypto.subtle.digest('SHA-256', encoded);
            return Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, '0')).join('');
        }
        // Fallback deterministic hash for non-secure test contexts without SubtleCrypto
        let hash = 2166136261;
        for (let i = 0; i < input.length; i++) {
            hash ^= input.charCodeAt(i);
            hash = Math.imul(hash, 16777619);
        }
        return (hash >>> 0).toString(16).padStart(8, '0');
    }

    // ===== VALIDATION =====
    function validateEmail(email) {
        return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(String(email || '').trim());
    }

    function validatePassword(password) {
        return typeof password === 'string' && password.length >= 8;
    }

    function isHttpEnv() {
        return typeof global.fetch === 'function' && global.location && global.location.protocol && global.location.protocol.startsWith('http');
    }

    // ===== AUTHENTICATION ACTIONS =====
    async function signUp({ name, email, password, role = 'founder' }) {
        const cleanName = String(name || '').trim();
        const cleanEmail = String(email || '').trim().toLowerCase();
        const validRoles = ['founder', 'operator', 'viewer'];
        const safeRole = validRoles.includes(role) ? role : 'founder';

        if (cleanName.length < 2) {
            return { ok: false, error: 'Please enter your full name (at least 2 characters).' };
        }
        if (!validateEmail(cleanEmail)) {
            return { ok: false, error: 'Please enter a valid email address.' };
        }
        if (!validatePassword(password)) {
            return { ok: false, error: 'Password must be at least 8 characters long.' };
        }

        if (isHttpEnv() && !global.__AUTH_LOCAL_TEST_MODE__) {
            try {
                const resp = await global.fetch('/api/auth/signup', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ name: cleanName, email: cleanEmail, password, role: safeRole })
                });
                const data = await resp.json();
                if (!resp.ok || !data.ok) {
                    return { ok: false, error: data.error || 'Sign up failed.' };
                }
                writeStore(SESSION_KEY, data.session);
                return {
                    ok: true,
                    user: data.user,
                    session: data.session,
                    workspace: data.workspace,
                    redirectTo: getPostAuthRedirect(data.session)
                };
            } catch {
                return { ok: false, error: 'Server unreachable during sign up.' };
            }
        }

        const users = readStore(USERS_KEY, []);
        if (users.some(u => u.email === cleanEmail)) {
            return { ok: false, error: 'An account with this email already exists. Please sign in.' };
        }

        const salt = generateRandomHex(16);
        const passwordHash = await hashPassword(password, salt);

        const newUser = {
            id: 'usr_' + generateRandomHex(8),
            name: cleanName,
            email: cleanEmail,
            role: safeRole,
            salt,
            passwordHash,
            createdAt: new Date().toISOString()
        };

        users.push(newUser);
        writeStore(USERS_KEY, users);

        const session = createSession(newUser);
        return {
            ok: true,
            user: sanitizeUser(newUser),
            session,
            redirectTo: getPostAuthRedirect(session)
        };
    }

    async function signIn({ email, password }) {
        const cleanEmail = String(email || '').trim().toLowerCase();

        if (!validateEmail(cleanEmail)) {
            return { ok: false, error: 'Please enter a valid email address.' };
        }
        if (!password) {
            return { ok: false, error: 'Please enter your password.' };
        }

        if (isHttpEnv() && !global.__AUTH_LOCAL_TEST_MODE__) {
            try {
                const resp = await global.fetch('/api/auth/signin', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ email: cleanEmail, password })
                });
                const data = await resp.json();
                if (!resp.ok || !data.ok) {
                    return { ok: false, error: data.error || 'Invalid email or password.' };
                }
                writeStore(SESSION_KEY, data.session);
                return {
                    ok: true,
                    user: data.user,
                    session: data.session,
                    workspace: data.workspace,
                    redirectTo: getPostAuthRedirect(data.session)
                };
            } catch {
                return { ok: false, error: 'Server unreachable during sign in.' };
            }
        }

        const users = readStore(USERS_KEY, []);
        const user = users.find(u => u.email === cleanEmail);
        if (!user) {
            return { ok: false, error: 'Invalid email or password.' };
        }

        const candidateHash = await hashPassword(password, user.salt);
        if (candidateHash !== user.passwordHash) {
            return { ok: false, error: 'Invalid email or password.' };
        }

        const session = createSession(user);
        return {
            ok: true,
            user: sanitizeUser(user),
            session,
            redirectTo: getPostAuthRedirect(session)
        };
    }

    function signOut() {
        const cur = readStore(SESSION_KEY, null);
        if (isHttpEnv() && cur && cur.token && !global.__AUTH_LOCAL_TEST_MODE__) {
            global.fetch('/api/auth/signout', {
                method: 'POST',
                headers: { 'Authorization': `Bearer ${cur.token}` }
            }).catch(() => {});
        }
        removeStore(SESSION_KEY);
        return { ok: true, redirectTo: 'auth' };
    }

    function createSession(user) {
        const session = {
            token: 'tok_' + generateRandomHex(24),
            userId: user.id,
            name: user.name,
            email: user.email,
            role: user.role,
            sessionVersion: user.sessionVersion || 1,
            issuedAt: Date.now(),
            expiresAt: Date.now() + SESSION_TTL_MS
        };
        writeStore(SESSION_KEY, session);
        if (typeof global.fetch === 'function' && global.location && global.location.protocol && global.location.protocol.startsWith('http')) {
            global.fetch('/api/auth/session-sync', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(session)
            }).catch(() => {});
        }
        return session;
    }

    function sanitizeUser(user) {
        return { id: user.id, name: user.name, email: user.email, role: user.role };
    }

    // ===== PASSWORD RESET FLOW (SECURE, SINGLE-USE, TIME-LIMITED, RATE-LIMITED) =====
    async function hashResetToken(rawToken) {
        return hashPassword(rawToken, 'reset_token_pepper_v1');
    }

    function checkResetRateLimit(email) {
        const now = Date.now();
        const records = readStore(RESET_RATE_KEY, {});
        const history = (records[email] || []).filter(ts => now - ts < RESET_RATE_WINDOW_MS);
        if (history.length >= RESET_RATE_MAX_REQUESTS) {
            return { allowed: false };
        }
        history.push(now);
        records[email] = history;
        writeStore(RESET_RATE_KEY, records);
        return { allowed: true };
    }

    async function requestPasswordReset({ email }) {
        const cleanEmail = String(email || '').trim().toLowerCase();
        if (!validateEmail(cleanEmail)) {
            return { ok: false, error: 'Please enter a valid email address.' };
        }

        const rate = checkResetRateLimit(cleanEmail);
        if (!rate.allowed) {
            return { ok: false, error: 'Too many reset requests. Please wait 15 minutes before trying again.' };
        }

        // Generic response prevents email enumeration
        const genericMessage = 'If an account exists for that email, a password reset link has been generated (valid for 15 minutes).';

        const users = readStore(USERS_KEY, []);
        const user = users.find(u => u.email === cleanEmail);
        if (!user) {
            return { ok: true, message: genericMessage };
        }

        const rawToken = generateRandomHex(32);
        const tokenHash = await hashResetToken(rawToken);
        const now = Date.now();

        // Invalidate any prior unused reset tokens for this user
        const tokens = readStore(RESET_TOKENS_KEY, []).filter(t => t.userId !== user.id && t.expiresAt > now);
        tokens.push({
            id: 'rst_' + generateRandomHex(8),
            userId: user.id,
            tokenHash,
            expiresAt: now + RESET_TOKEN_TTL_MS,
            used: false,
            createdAt: now
        });
        writeStore(RESET_TOKENS_KEY, tokens);

        const baseOrigin = (global.location && global.location.origin && global.location.origin !== 'null')
            ? global.location.origin + global.location.pathname
            : 'http://localhost:3847/';

        return {
            ok: true,
            message: genericMessage,
            // Preview URL is returned for local/offline mode; in production send via backend email service
            previewResetUrl: `${baseOrigin}?reset_token=${rawToken}`,
            rawTokenForLocalPreview: rawToken
        };
    }

    async function resetPassword({ token, newPassword }) {
        const cleanToken = String(token || '').trim();
        if (!cleanToken) {
            return { ok: false, error: 'Reset token is missing or invalid.' };
        }
        if (!validatePassword(newPassword)) {
            return { ok: false, error: 'New password must be at least 8 characters long.' };
        }

        const tokenHash = await hashResetToken(cleanToken);
        const tokens = readStore(RESET_TOKENS_KEY, []);
        const record = tokens.find(t => t.tokenHash === tokenHash);

        if (!record) {
            return { ok: false, error: 'Invalid or unrecognized password reset link.' };
        }
        if (record.used) {
            return { ok: false, error: 'This password reset link has already been used.' };
        }
        if (Date.now() > record.expiresAt) {
            return { ok: false, error: 'This password reset link has expired. Please request a new one.' };
        }

        const users = readStore(USERS_KEY, []);
        const userIdx = users.findIndex(u => u.id === record.userId);
        if (userIdx === -1) {
            return { ok: false, error: 'Associated account could not be found.' };
        }

        const newSalt = generateRandomHex(16);
        const newHash = await hashPassword(newPassword, newSalt);
        users[userIdx].salt = newSalt;
        users[userIdx].passwordHash = newHash;
        users[userIdx].sessionVersion = (users[userIdx].sessionVersion || 1) + 1;
        writeStore(USERS_KEY, users);

        // Enforce single-use
        record.used = true;
        record.usedAt = Date.now();
        writeStore(RESET_TOKENS_KEY, tokens);

        // Invalidate active session
        removeStore(SESSION_KEY);

        return {
            ok: true,
            message: 'Password updated successfully. All previous sessions have been signed out — please sign in with your new password.'
        };
    }

    // ===== AUTHORITY / AUTHORIZATION LOGIC =====
    function getCurrentSession() {
        const session = readStore(SESSION_KEY, null);
        if (!session || !session.token) return null;
        if (Date.now() > session.expiresAt) {
            removeStore(SESSION_KEY);
            return null;
        }
        if (!isHttpEnv() || global.__AUTH_LOCAL_TEST_MODE__) {
            const users = readStore(USERS_KEY, []);
            const user = users.find(u => u.id === session.userId);
            if (!user || (user.sessionVersion || 1) !== (session.sessionVersion || 1)) {
                removeStore(SESSION_KEY);
                return null;
            }
        }
        return session;
    }

    function isAuthenticated(session = getCurrentSession()) {
        return Boolean(session && session.token && Date.now() <= session.expiresAt);
    }

    function canAccessPage(pageId, session = getCurrentSession()) {
        if (PUBLIC_PAGES.includes(pageId)) return true;
        if (!isAuthenticated(session)) return false;
        if (!PROTECTED_PAGES.includes(pageId)) return false;
        return canPerformAction('view_protected', session);
    }

    function canPerformAction(actionName, session = getCurrentSession()) {
        if (!isAuthenticated(session)) return false;
        const perms = ROLE_PERMISSIONS[session.role] || [];
        return perms.includes(actionName);
    }

    function getPostAuthRedirect(session = getCurrentSession()) {
        if (!isAuthenticated(session)) return 'auth';
        if (session.role === 'viewer') return 'dashboard';
        return 'overview';
    }

    global.Authority = {
        signUp,
        signIn,
        signOut,
        requestPasswordReset,
        resetPassword,
        getCurrentSession,
        isAuthenticated,
        canAccessPage,
        canPerformAction,
        getPostAuthRedirect,
        hashPassword,
        ROLE_PERMISSIONS,
        PROTECTED_PAGES
    };
})(typeof window !== 'undefined' ? window : globalThis);
