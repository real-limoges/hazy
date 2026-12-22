module SpecHook (hook) where

import System.Timeout (timeout)
import Test.Hspec

-- A hang detector, not a speed check: generous enough that a correct build never trips it.
deadlineSeconds :: Int
deadlineSeconds = 60

hook :: Spec -> Spec
hook = around_ withDeadline

withDeadline :: IO () -> IO ()
withDeadline action = do
    outcome <- timeout (deadlineSeconds * 1000000) action
    case outcome of
        Just () -> pure ()
        Nothing -> expectationFailure ("timed out after " <> show deadlineSeconds <> " seconds")
