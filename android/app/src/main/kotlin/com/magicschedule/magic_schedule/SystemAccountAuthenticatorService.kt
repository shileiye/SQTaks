package com.magicschedule.magic_schedule

import android.accounts.AbstractAccountAuthenticator
import android.accounts.Account
import android.accounts.AccountAuthenticatorResponse
import android.accounts.AccountManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.IBinder

/**
 * 「神奇日程」账号类型（ACCOUNT_TYPE）的桩认证器（参照 DAVx⁵ 的 AccountsService）：
 * 账号由应用内「同步中心 → 系统账号同步」创建，不在此提供登录界面；
 * 作用是在 AccountManager 中注册账号类型与可见名称/图标，使 MIUI 通讯录、日历按账号展示与同步。
 */
class SqtaksAuthenticator(private val context: Context) : AbstractAccountAuthenticator(context) {
    override fun editProperties(response: AccountAuthenticatorResponse?, accountType: String?): Bundle? = null

    override fun addAccount(
        response: AccountAuthenticatorResponse?,
        accountType: String?,
        authTokenType: String?,
        requiredFeatures: Array<out String>?,
        options: Bundle?
    ): Bundle? {
        val bundle = Bundle()
        bundle.putString(AccountManager.KEY_ERROR_MESSAGE, "请在「神奇日程」应用内的 同步中心 → 系统账号同步 接入账号")
        return bundle
    }

    override fun confirmCredentials(
        response: AccountAuthenticatorResponse?, account: Account?, options: Bundle?
    ): Bundle? = null

    override fun getAuthToken(
        response: AccountAuthenticatorResponse?,
        account: Account?,
        authTokenType: String?,
        options: Bundle?
    ): Bundle? = null

    override fun getAuthTokenLabel(authTokenType: String?): String? = null

    override fun updateCredentials(
        response: AccountAuthenticatorResponse?,
        account: Account?,
        authTokenType: String?,
        options: Bundle?
    ): Bundle? = null

    override fun hasFeatures(
        response: AccountAuthenticatorResponse?, account: Account?, features: Array<out String>?
    ): Bundle {
        val bundle = Bundle()
        bundle.putBoolean(AccountManager.KEY_BOOLEAN_RESULT, false)
        return bundle
    }
}

class SystemAccountAuthenticatorService : Service() {
    private val authenticator by lazy { SqtaksAuthenticator(applicationContext) }
    private val binder by lazy { authenticator.getIBinder() }

    override fun onBind(intent: Intent?): IBinder? {
        return if (intent?.action == AccountManager.ACTION_AUTHENTICATOR_INTENT) binder else null
    }
}

/**
 * v0.3.1：「神奇通讯录」联系人账号类型（CONTACTS_ACCOUNT_TYPE）的认证器服务。
 * 与「神奇日程」账号同用一个桩认证器，仅通过 res/xml/authenticator_contacts.xml 声明独立类型与显示名，
 * 让 MIUI 通讯录的账号列表里单独出现「神奇通讯录」。
 */
class SystemContactsAccountAuthenticatorService : Service() {
    private val authenticator by lazy { SqtaksAuthenticator(applicationContext) }
    private val binder by lazy { authenticator.getIBinder() }

    override fun onBind(intent: Intent?): IBinder? {
        return if (intent?.action == AccountManager.ACTION_AUTHENTICATOR_INTENT) binder else null
    }
}
