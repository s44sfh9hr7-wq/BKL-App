SELECT cron.schedule('bkl-regular-mail-dispatch','* * * * *','select bkl_mail_internal.tick_regular_mail()');
