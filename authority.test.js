/**
 * auth/authority.test.js
 * Basic unit tests for Authority module (logged out, sign up validation,
 * password hashing, invalid credentials, role-based access, and sign out).
 */
async function runAuthorityTests() {
    const results = [];
    function assert(name, condition, detail = '') {
        results.push({ name, passed: Boolean(condition), detail });
    }

    // Clean slate before tests (run in isolated local test mode)
    window.__AUTH_LOCAL_TEST_MODE__ = true;
    localStorage.removeItem('bo_auth_users_v1');
    localStorage.removeItem('bo_auth_session_v1');

    // 1. Logged-out state
    assert('Logged out: isAuthenticated() is false', Authority.isAuthenticated() === false);
    assert('Logged out: cannot access protected page "overview"', Authority.canAccessPage('overview') === false);
    assert('Logged out: cannot perform "edit_prospect"', Authority.canPerformAction('edit_prospect') === false);
    assert('Logged out: redirect goes to "auth"', Authority.getPostAuthRedirect() === 'auth');

    // 2. Sign Up validation
    const badEmail = await Authority.signUp({ name: 'Test', email: 'not-an-email', password: 'password123' });
    assert('Sign Up rejects invalid email', badEmail.ok === false);

    const shortPw = await Authority.signUp({ name: 'Test', email: 'test@example.com', password: '123' });
    assert('Sign Up rejects short password (<8 chars)', shortPw.ok === false);

    // 3. Successful Sign Up (founder) & no plain-text password stored
    const rawPassword = 'FounderSecurePassword!99';
    const upRes = await Authority.signUp({
        name: 'Aarav Founder',
        email: 'aarav@founderops.io',
        password: rawPassword,
        role: 'founder'
    });
    assert('Sign Up succeeds for valid founder', upRes.ok === true && upRes.redirectTo === 'overview');

    const storedUsers = JSON.parse(localStorage.getItem('bo_auth_users_v1') || '[]');
    assert('Password is NOT stored in plain text', storedUsers.length === 1 && !JSON.stringify(storedUsers).includes(rawPassword));
    assert('User has salt and passwordHash', Boolean(storedUsers[0].salt && storedUsers[0].passwordHash));

    // 4. Duplicate email check
    const dupRes = await Authority.signUp({
        name: 'Duplicate',
        email: 'aarav@founderops.io',
        password: 'AnotherPassword123'
    });
    assert('Sign Up blocks duplicate email', dupRes.ok === false);

    // 5. Sign Out revokes access
    Authority.signOut();
    assert('Sign Out clears session', Authority.isAuthenticated() === false);
    assert('After Sign Out: protected page blocked', Authority.canAccessPage('prospects') === false);

    // 6. Wrong credentials on Sign In
    const wrongPw = await Authority.signIn({ email: 'aarav@founderops.io', password: 'WrongPassword!' });
    assert('Sign In rejects wrong password', wrongPw.ok === false && Authority.isAuthenticated() === false);

    // 7. Valid Sign In grants access & redirects
    const goodIn = await Authority.signIn({ email: 'aarav@founderops.io', password: rawPassword });
    assert('Sign In succeeds with valid credentials', goodIn.ok === true && Authority.isAuthenticated() === true);
    assert('Founder can access "prospects"', Authority.canAccessPage('prospects') === true);
    assert('Founder can perform "delete_prospect"', Authority.canPerformAction('delete_prospect') === true);

    // 8. Viewer role restrictions
    Authority.signOut();
    const viewerUp = await Authority.signUp({
        name: 'HR Reviewer',
        email: 'hr@company.com',
        password: 'ViewerPassword123',
        role: 'viewer'
    });
    assert('Viewer redirects to "dashboard"', viewerUp.ok === true && viewerUp.redirectTo === 'dashboard');
    assert('Viewer can access "dashboard"', Authority.canAccessPage('dashboard') === true);
    assert('Viewer CANNOT perform "delete_prospect"', Authority.canPerformAction('delete_prospect') === false);

    // 9. Password Reset Flow: Generic response (no email enumeration), single-use, expiry & session invalidation
    Authority.signOut();
    await Authority.signIn({ email: 'aarav@founderops.io', password: rawPassword });
    const oldSession = Authority.getCurrentSession();
    assert('Pre-reset session is active', Authority.isAuthenticated(oldSession) === true);

    const resetExisting = await Authority.requestPasswordReset({ email: 'aarav@founderops.io' });
    const resetMissing = await Authority.requestPasswordReset({ email: 'unknown@nowhere.com' });
    assert('Forgot password returns generic identical message (no email enumeration)', resetExisting.ok && resetMissing.ok && resetExisting.message === resetMissing.message);

    const token = resetExisting.rawTokenForLocalPreview;
    assert('Reset token is hashed in storage (raw token not stored)', !JSON.stringify(localStorage.getItem('bo_auth_reset_tokens_v1')).includes(token));

    const newPw = 'BrandNewFounderPass!2026';
    const resetDone = await Authority.resetPassword({ token, newPassword: newPw });
    assert('Password reset succeeds with valid token', resetDone.ok === true);
    assert('Previous session invalidated after password reset', Authority.isAuthenticated(oldSession) === false);

    const reuseAttempt = await Authority.resetPassword({ token, newPassword: 'AnotherPassword123' });
    assert('Single-use enforced: reusing reset token fails', reuseAttempt.ok === false);

    // Test expired reset token
    const reqForExpiry = await Authority.requestPasswordReset({ email: 'aarav@founderops.io' });
    const storedTokens = JSON.parse(localStorage.getItem('bo_auth_reset_tokens_v1') || '[]');
    storedTokens.forEach(t => { t.expiresAt = Date.now() - 1000; });
    localStorage.setItem('bo_auth_reset_tokens_v1', JSON.stringify(storedTokens));
    const expiredRes = await Authority.resetPassword({ token: reqForExpiry.rawTokenForLocalPreview, newPassword: 'ExpiredTestPassword1' });
    assert('Expired reset token is rejected', expiredRes.ok === false);

    // Test rate limiting (>3 requests in 15m)
    const rate4 = await Authority.requestPasswordReset({ email: 'aarav@founderops.io' });
    assert('Rate limit blocks 4th reset request in 15 min', rate4.ok === false);

    // 10. Google Sheets Export & Append (success & failure paths)
    if (typeof GoogleSheetsSync !== 'undefined') {
        const mockSuccessFetch = async (url) => ({
            ok: true,
            status: 200,
            json: async () => ({ spreadsheetId: 'sheet_123', values: [['Test Co', 'SaaS', '50', 'Pune', 'Manual ops', 'Hiring', 'Hello', 'High']] })
        });
        const expOk = await GoogleSheetsSync.createAndExportSheet({
            title: 'Test Export',
            prospects: [{ name: 'Test Co', priority: 'High' }],
            accessToken: 'mock_oauth_token',
            fetchFn: mockSuccessFetch
        });
        assert('Google Sheets create & export succeeds', expOk.ok === true && expOk.spreadsheetId === 'sheet_123');
        assert('Last-used Sheet ID is remembered', GoogleSheetsSync.getLastSheetConfig().spreadsheetId === 'sheet_123');

        const mockFailFetch = async () => ({
            ok: false,
            status: 403,
            json: async () => ({ error: { message: 'Insufficient Google Sheets permissions' } })
        });
        const expFail = await GoogleSheetsSync.appendToExistingSheet({
            spreadsheetId: 'sheet_123',
            prospects: [{ name: 'Test Co' }],
            accessToken: 'mock_oauth_token',
            fetchFn: mockFailFetch
        });
        assert('Google Sheets export failure returns clear error', expFail.ok === false && expFail.error.includes('Insufficient'));
    }

    // Clean up test data
    localStorage.removeItem('bo_auth_users_v1');
    localStorage.removeItem('bo_auth_session_v1');
    localStorage.removeItem('bo_auth_reset_tokens_v1');
    localStorage.removeItem('bo_auth_reset_rate_v1');
    localStorage.removeItem('bo_gsheets_last_v1');

    return results;
}
