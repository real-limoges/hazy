module Hazy.Algorithms.FCMSpec (spec) where

import Data.Functor (void)
import Data.Vector (Vector)
import Data.Vector qualified as V
import Hazy.Algorithms.FCM
import Test.Hspec
import Test.Hspec.QuickCheck (prop)
import Test.QuickCheck

twoClusterData :: Vector (Vector Double)
twoClusterData = V.fromList $ map (V.singleton) [1, 2, 3, 10, 11, 12]

points :: [[Double]] -> Vector (Vector Double)
points = V.fromList . map V.fromList

runFCM :: FCMConfig -> Vector (Vector Double) -> FCMResult
runFCM cfg xs = either (error . ("fcm refused: " <>) . show) id (fcm cfg xs)

refusal :: FCMConfig -> Vector (Vector Double) -> Either FCMError ()
refusal cfg xs = void (fcm cfg xs)

-- | Clusters, fuzziness, and points that 'fcm' accepts.
validInput :: Gen (Int, Double, Vector (Vector Double))
validInput = do
    n <- chooseInt (1, 12)
    dims <- chooseInt (1, 3)
    c <- chooseInt (1, n)
    m <- choose (1.1, 5.0)
    -- A small pool of repeated coordinates makes coincident points, and so
    -- points sitting exactly on centers, common.
    xs <- vectorOf n (vectorOf dims (frequency [(3, choose (-100, 100)), (1, elements [-1, 0, 1])]))
    pure (c, m, points xs)

-- | J_m: the sum over points and clusters of u^m times squared distance.
objective :: Double -> Vector (Vector Double) -> FCMResult -> Double
objective m xs r = V.sum (V.zipWith pointCost xs (fcmMembership r))
  where
    pointCost x row = V.sum (V.zipWith (\u c -> u ** m * squaredDistance x c) row (fcmCenters r))
    squaredDistance a b = V.sum (V.zipWith (\p q -> (p - q) * (p - q)) a b)

allFinite :: FCMResult -> Bool
allFinite r = all finiteRow (fcmCenters r) && all finiteRow (fcmMembership r)
  where
    finiteRow = V.all (\x -> not (isNaN x || isInfinite x))

spec :: Spec
spec = describe "Hazy.Algorithms.FCM" $ do
    let cfg = defaultConfig 2
        result = runFCM cfg twoClusterData

    describe "known-answer: two well-separated 1D clusters" $ do
        it "finds two centers" $
            V.length (fcmCenters result) `shouldBe` 2

        it "centers are near 2 and 11" $ do
            let cs = V.toList $ V.map V.head (fcmCenters result)
                (lo, hi) = case cs of
                    [a, b]
                        | a <= b -> (a, b)
                        | otherwise -> (b, a)
                    _ -> error "expected 2 centers"
            lo `shouldSatisfy` (\x -> abs (x - 2.0) < 0.5)
            hi `shouldSatisfy` (\x -> abs (x - 11.0) < 0.5)

        it "high membership for closest cluster" $ do
            let row0 = fcmMembership result `V.unsafeIndex` 0
                maxU = V.maximum row0
            maxU `shouldSatisfy` (> 0.9)

    describe "properties" $ do
        it "all degrees in [0,1]" $ do
            let allDegrees = concatMap V.toList (V.toList (fcmMembership result))
            all (\d -> d >= 0 && d <= 1) allDegrees `shouldBe` True

        it "rows sum to ~1.0" $ do
            let sums = V.toList $ V.map V.sum (fcmMembership result)
            all (\s -> abs (s - 1.0) < 1e-9) sums `shouldBe` True

        it "iterations <= maxIter" $
            fcmIterations result `shouldSatisfy` (<= fcmMaxIter cfg)

        prop "degrees bounded for random data" $ \(Positive n') ->
            let n = max 2 (min n' 20)
                xs = V.generate n (\i -> V.singleton (fromIntegral i :: Double))
                r = runFCM (defaultConfig 2) xs
             in all
                    (\row -> all (\d -> d >= 0 && d <= 1) (V.toList row))
                    (V.toList (fcmMembership r))

        prop "every membership row sums to 1 on random valid input" $
            forAll validInput $ \(c, m, xs) ->
                let r = runFCM (defaultConfig c){fcmFuzziness = m} xs
                 in counterexample (show (fcmMembership r)) $
                        all (\row -> abs (V.sum row - 1.0) < 1e-9) (fcmMembership r)

        prop "the objective never increases from one iteration to the next" $
            forAll validInput $ \(c, m, xs) ->
                -- Capping the iteration count at 1, 2, ... exposes each
                -- successive state of the alternating optimization.
                let costs = [objective m xs (runFCM (defaultConfig c){fcmFuzziness = m, fcmMaxIter = k} xs) | k <- [1 .. 30]]
                    tolerance = 1e-9 * maximum costs
                 in counterexample (show costs) $
                        and (zipWith (\earlier later -> later <= earlier + tolerance) costs (drop 1 costs))

    describe "coincident centers" $
        it "splits a point on two coincident centers evenly" $ do
            -- Identical points pull both centers onto the same spot exactly.
            let r = runFCM (defaultConfig 2) (points [[1], [1]])
            V.toList (V.map V.toList (fcmMembership r)) `shouldBe` [[0.5, 0.5], [0.5, 0.5]]

    describe "refusals" $ do
        it "refuses no points" $
            refusal cfg V.empty `shouldBe` Left NoPoints

        it "refuses points with no coordinates" $
            refusal cfg (points [[], []]) `shouldBe` Left EmptyPoints

        it "refuses a point shorter than the first" $
            refusal cfg (points [[0, 0], [1, 1], [2]]) `shouldBe` Left (RaggedPoint 2 2 1)

        it "refuses a point longer than the first" $
            refusal cfg (points [[0], [1, 1]]) `shouldBe` Left (RaggedPoint 1 1 2)

        it "refuses a NaN coordinate" $
            refusal cfg (points [[0], [0 / 0], [2]]) `shouldBe` Left (NonFiniteCoordinate 1)

        it "refuses an infinite coordinate" $
            refusal cfg (points [[0], [1], [1 / 0]]) `shouldBe` Left (NonFiniteCoordinate 2)

        it "refuses zero clusters" $
            refusal (defaultConfig 0) twoClusterData `shouldBe` Left (ClustersNotPositive 0)

        it "refuses more clusters than points" $
            refusal (defaultConfig 7) twoClusterData `shouldBe` Left (MoreClustersThanPoints 7 6)

        it "refuses fuzziness of exactly 1" $
            refusal cfg{fcmFuzziness = 1.0} twoClusterData `shouldBe` Left (FuzzinessOutOfRange 1.0)

        it "refuses fuzziness below 1" $
            refusal cfg{fcmFuzziness = 0.5} twoClusterData `shouldBe` Left (FuzzinessOutOfRange 0.5)

        it "refuses infinite fuzziness" $
            refusal cfg{fcmFuzziness = 1 / 0} twoClusterData `shouldBe` Left (FuzzinessOutOfRange (1 / 0))

        it "refuses NaN fuzziness" $
            refusal cfg{fcmFuzziness = 0 / 0} twoClusterData `shouldSatisfy` \case
                Left (FuzzinessOutOfRange m) -> isNaN m
                _ -> False

        it "refuses zero epsilon" $
            refusal cfg{fcmEpsilon = 0} twoClusterData `shouldBe` Left (EpsilonNotPositive 0)

        it "refuses zero max iterations" $
            refusal cfg{fcmMaxIter = 0} twoClusterData `shouldBe` Left (MaxIterNotPositive 0)

    describe "finite results" $ do
        it "stays finite on coordinates near the top of the Double range" $ do
            let r = runFCM cfg (V.map (V.map (* 1e300)) twoClusterData)
            allFinite r `shouldBe` True
            V.length (fcmCenters r) `shouldBe` 2

        it "stays finite with a very large fuzziness" $
            allFinite (runFCM cfg{fcmFuzziness = 1e4} twoClusterData) `shouldBe` True

        it "stays finite when clusters equal points" $
            allFinite (runFCM (defaultConfig 6) twoClusterData) `shouldBe` True
