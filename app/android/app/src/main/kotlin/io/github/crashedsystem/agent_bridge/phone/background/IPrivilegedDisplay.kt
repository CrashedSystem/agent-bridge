package io.github.crashedsystem.agent_bridge.phone.background

import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.IInterface
import android.os.Parcel
import android.os.Parcelable
import android.os.RemoteException
import androidx.annotation.Keep

/**
 * Manual Binder interface (no AIDL codegen dependency) using a single [Bundle]-in / [Bundle]-out
 * transaction for maximum portability across Shizuku UserService and future Self-ADB transports.
 */
@Keep
interface IPrivilegedDisplay : IInterface {
    @Throws(RemoteException::class)
    fun execute(request: Bundle): Bundle

    @Keep
    abstract class Stub : Binder(), IPrivilegedDisplay {
        init {
            attachInterface(this, DESCRIPTOR)
        }

        override fun asBinder(): IBinder = this

        /**
         * Called on the original Binder thread BEFORE executing any transaction (including
         * [SHIZUKU_DESTROY_TRANSACTION]) so subclasses can enforce caller UID authentication.
         */
        protected open fun verifyCallerOnBinderThread() = Unit

        /**
         * Invoked when Shizuku sends [SHIZUKU_DESTROY_TRANSACTION] (16777115) after caller
         * UID verification succeeds.
         */
        protected open fun onShizukuDestroy() = Unit

        @Throws(RemoteException::class)
        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            when (code) {
                INTERFACE_TRANSACTION -> {
                    reply?.writeString(DESCRIPTOR)
                    return true
                }
                SHIZUKU_DESTROY_TRANSACTION -> {
                    verifyCallerOnBinderThread()
                    onShizukuDestroy()
                    reply?.writeNoException()
                    return true
                }
                TXN_EXECUTE -> {
                    verifyCallerOnBinderThread()
                    data.enforceInterface(DESCRIPTOR)
                    val request = if (data.readInt() != 0) {
                        Bundle.CREATOR.createFromParcel(data)
                    } else {
                        Bundle()
                    }
                    val response = execute(request)
                    reply?.writeNoException()
                    if (reply != null) {
                        reply.writeInt(1)
                        response.writeToParcel(reply, Parcelable.PARCELABLE_WRITE_RETURN_VALUE)
                    }
                    return true
                }
                else -> return super.onTransact(code, data, reply, flags)
            }
        }

        @Keep
        private class Proxy(private val remote: IBinder) : IPrivilegedDisplay {
            override fun asBinder(): IBinder = remote

            @Throws(RemoteException::class)
            override fun execute(request: Bundle): Bundle {
                val data = Parcel.obtain()
                val reply = Parcel.obtain()
                return try {
                    data.writeInterfaceToken(DESCRIPTOR)
                    data.writeInt(1)
                    request.writeToParcel(data, 0)
                    val status = remote.transact(TXN_EXECUTE, data, reply, 0)
                    if (!status) {
                        throw RemoteException("Binder transact returned false for $DESCRIPTOR")
                    }
                    reply.readException()
                    if (reply.readInt() != 0) {
                        Bundle.CREATOR.createFromParcel(reply)
                    } else {
                        Proto.errorBundle(Proto.ERROR.INTERNAL_ERROR, "Empty Binder reply")
                    }
                } finally {
                    reply.recycle()
                    data.recycle()
                }
            }
        }

        companion object {
            const val DESCRIPTOR: String = "io.github.crashedsystem.agent_bridge.phone.background.IPrivilegedDisplay"
            const val TXN_EXECUTE: Int = IBinder.FIRST_CALL_TRANSACTION
            const val SHIZUKU_DESTROY_TRANSACTION: Int = 16777115

            fun asInterface(binder: IBinder?): IPrivilegedDisplay? {
                if (binder == null) return null
                val local = binder.queryLocalInterface(DESCRIPTOR)
                if (local is IPrivilegedDisplay) return local
                return Proxy(binder)
            }
        }
    }
}
