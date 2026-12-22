SELECT cron.schedule('bkl-account-delete-receipt-purge','17 3 * * *','select bkl_account_internal.purge_expired_delete_receipts()');
