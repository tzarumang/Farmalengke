-- M3: a listing that has arrived at a bagsakan and been agreed at intake.
--
-- In a file of its own because a new enum value cannot be used in the same
-- transaction that adds it, and a migration runner may wrap each file in one.

alter type public.listing_status add value if not exists 'delivered';
